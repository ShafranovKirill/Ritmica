defmodule Ritmica.BookingsTest do
  use Ritmica.DataCase, async: true
  import Ecto.Query
  import Ritmica.SchedulingFixtures

  alias Ritmica.Customers.Customer
  alias Ritmica.{Bookings, Catalog, Customers, Notes, Organizations, Scheduling}
  alias Ritmica.Scheduling.{Booking, Event, Journal, Occupancy, Projection, Session}

  test "booking snapshots survive catalog changes and a retry returns the original result" do
    s = studio()
    p = performer(s)
    shift(s, p)

    request =
      %{selection(s, moment(s, ~T[10:00:00]), p) | performer_id: p.id}
      |> Map.put(:comment, "Arrival instructions")

    assert {:ok, [id]} = book(s, "first", [request])

    offer(s, p, s.branch, %{price_minor: 250_000, public: true})

    assert {:ok, _} =
             Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
               name: "New Pilates",
               duration_minutes: 45
             })

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               cancellation_notice_minutes: 120
             })

    assert {:ok, [^id]} = book(s, "first", [request])
    assert {:error, :idempotency_conflict} = book(s, "first", [%{request | comment: "changed"}])

    assert %Booking{
             price_minor: 150_000,
             currency: "RUB",
             terms: terms,
             comment: "Arrival instructions"
           } = Repo.get!(Booking, id)

    assert %{
             "service_name" => "Pilates",
             "duration_minutes" => 30,
             "buffer_before_minutes" => 15,
             "policy" => %{"cancellation_notice_minutes" => 0}
           } = terms

    assert {:ok, [%{kind: :confirmed, actor_id: actor_id, initiative: :staff}]} =
             Journal.booking_history(s.owner.id, s.org.id, id)

    assert actor_id == s.owner.id
  end

  test "recurring individual command leaves no partial rows or events and returns the conflicted date" do
    s = studio()
    p = performer(s)
    shift(s, p)
    conflict = Date.add(s.day, 7)
    busy = moment(s, ~T[10:00:00], conflict)
    assert {:ok, [_]} = book(s, "existing", [selection(s, busy, p)])
    request = selection(s, moment(s, ~T[10:00:00]), p) |> Map.delete(:starts_at)
    weekly = %{first_day: s.day, time: ~T[10:00:00], count: 3}

    assert {:error, {:unavailable, [%{starts_at: ^busy}]}} =
             Bookings.book_weekly(s.owner.id, s.org.id, "weekly", s.customer.id, request, weekly)

    assert count(s, Booking) == 1
    assert count(s, Event) == 1
    assert count(s, Occupancy) == 1

    assert {:ok, [_, _]} =
             Bookings.book_weekly(
               s.owner.id,
               s.org.id,
               "weekly",
               s.customer.id,
               request,
               Map.merge(weekly, %{every_weeks: 2, count: 2})
             )

    assert count(s, Booking) == 3
  end

  test "group batch with one full session leaves the other selections and event stream untouched" do
    s = studio()
    p = performer(s)
    shift(s, p)
    dates = Enum.map(0..2, &Date.add(s.day, &1 * 7))
    %{sessions: sessions} = series(s, p, Enum.map(dates, &moment(s, ~T[10:00:00], &1)), 1)
    [first, full, third] = Enum.map(sessions, &%{branch_id: s.branch.id, session_id: &1.id})
    assert {:ok, [_]} = book(s, "fill", [full])

    other = new_customer(s)

    assert {:error, {:unavailable, [conflict]}} =
             Bookings.book(s.owner.id, s.org.id, "batch", other.id, [first, full, third])

    assert conflict == full
    assert count(s, Booking) == 1
    assert count(s, Event) == 1
    assert count(s, Occupancy) == 3
    assert {:ok, [_, _]} = Bookings.book(s.owner.id, s.org.id, "batch", other.id, [first, third])
    assert count(s, Booking) == 3
  end

  test "failed transfer preserves original interval and events, then a successful transfer links both records" do
    s = studio()
    p = performer(s)
    shift(s, p)
    first = selection(s, moment(s, ~T[10:00:00]), p)
    full = selection(s, moment(s, ~T[12:00:00]), p)
    assert {:ok, [original]} = book(s, "first", [first])
    assert {:ok, [_]} = book(s, "full", [full])

    assert {:ok, _} =
             Notes.create(s.owner.id, s.org.id, {:booking, original}, %{body: "Private note"})

    assert {:error, {:unavailable, [_]}} =
             Bookings.reschedule(s.owner.id, s.org.id, "move", original, full)

    assert %Booking{status: :confirmed, occupancy_id: occupancy_id} = Repo.get!(Booking, original)
    assert Repo.get!(Occupancy, occupancy_id).active
    assert {:ok, [%{kind: :confirmed}]} = Journal.booking_history(s.owner.id, s.org.id, original)

    # New buffered interval overlaps part of the original one.
    target = selection(s, moment(s, ~T[10:15:00]), p)

    assert {:ok, [replacement]} =
             Bookings.reschedule(s.owner.id, s.org.id, "move", original, target)

    assert {:ok, [^replacement]} =
             Bookings.reschedule(s.owner.id, s.org.id, "move", original, target)

    refute original == replacement
    assert %Booking{status: :cancelled} = Repo.get!(Booking, original)

    assert %Booking{status: :confirmed, rescheduled_from_id: ^original} =
             Repo.get!(Booking, replacement)

    refute Repo.get!(Occupancy, occupancy_id).active

    assert {:ok, [%{kind: :confirmed}, %{kind: :rescheduled, related_booking_id: ^replacement}]} =
             Journal.booking_history(s.owner.id, s.org.id, original)

    assert {:ok, [%{body: "Private note"}]} =
             Notes.list(s.owner.id, s.org.id, {:booking, original})
  end

  test "a confirmed group transfer frees its old place; a failed one preserves it" do
    s = studio()
    p = performer(s)
    shift(s, p)

    %{sessions: sessions} =
      series(s, p, Enum.map([~T[10:00:00], ~T[12:00:00], ~T[14:00:00]], &moment(s, &1)), 1)

    [first, second, third] = Enum.map(sessions, &%{branch_id: s.branch.id, session_id: &1.id})
    assert {:ok, [id]} = book(s, "first", [first])
    assert {:ok, [_]} = book(s, "second", [second])

    assert {:error, {:unavailable, [_]}} =
             Bookings.reschedule(s.owner.id, s.org.id, "move", id, second)

    assert {:ok, %{sessions: [%{remaining: 0}, %{remaining: 0}, %{remaining: 1}]}} =
             Scheduling.availability(s.owner.id, s.org.id, s.branch.id, s.service.id, s.day)

    assert {:ok, [_]} = Bookings.reschedule(s.owner.id, s.org.id, "move", id, third)

    assert {:ok, %{sessions: [%{remaining: 1}, %{remaining: 0}, %{remaining: 0}]}} =
             Scheduling.availability(s.owner.id, s.org.id, s.branch.id, s.service.id, s.day)
  end

  test "trainer replacement preserves previous sessions and bookings, and rolls back on a later conflict" do
    s = studio()
    Ritmica.SchedulingFixtures.shared_space!(s, 6)
    p = performer(s)
    new = performer(s, "Replacement")
    shift(s, p)
    shift(s, new)
    dates = Enum.map(0..2, &Date.add(s.day, &1 * 7))
    starts = Enum.map(dates, &moment(s, ~T[10:00:00], &1))

    assert {:ok, %{series: series, sessions: [previous, to_change, blocked]}} =
             Scheduling.create_series(s.owner.id, s.org.id, s.branch.id, s.service.id, %{
               name: "Weekly",
               weekly: %{first_day: s.day, time: ~T[10:00:00], count: 3},
               performer_id: p.id,
               capacity: 2
             })

    assert Enum.map([previous, to_change, blocked], & &1.starts_at) == starts

    assert {:ok, [participant]} =
             book(s, "place", [%{branch_id: s.branch.id, session_id: to_change.id}])

    assert {:ok, [conflict]} = book(s, "trainer-busy", [selection(s, blocked.starts_at, new)])

    assert {:error, {:unavailable, [blocked.starts_at]}} ==
             Scheduling.replace_trainer(
               s.owner.id,
               s.org.id,
               series.id,
               {:from, Enum.at(dates, 1)},
               new.id
             )

    assert Repo.get!(Session, to_change.id).performer_id == p.id

    assert {:ok, [^conflict]} =
             Bookings.cancel(s.owner.id, s.org.id, "cancel", conflict, "trainer available")

    assert {:ok, [updated, later]} =
             Scheduling.replace_trainer(
               s.owner.id,
               s.org.id,
               series.id,
               {:from, Enum.at(dates, 1)},
               new.id
             )

    assert updated.id == to_change.id and updated.capacity == 2 and updated.performer_id == new.id
    assert later.id == blocked.id and later.performer_id == new.id
    assert Repo.get!(Session, previous.id).performer_id == p.id
    assert %Booking{session_id: session_id, status: :confirmed} = Repo.get!(Booking, participant)
    assert Repo.get!(Booking, participant).terms["performer_id"] == new.id
    assert Repo.get!(Booking, participant).terms["performer_name"] == new.name
    assert session_id == to_change.id

    assert {:ok, [%{id: same_id, performer_id: performer_id}]} =
             Scheduling.replace_trainer(
               s.owner.id,
               s.org.id,
               series.id,
               {:session, later.id},
               p.id
             )

    assert same_id == later.id and performer_id == p.id
  end

  test "cross-branch occupancy invalidates cached local days of the same performer" do
    s = studio()
    p = performer(s)
    branch = add_branch(s)
    offer(s, p, branch)
    shift(s, p)
    shift(s, p, %{}, branch)
    starts = moment(s, ~T[10:00:00])

    assert {:ok, %{slots: [_ | _]}} =
             Scheduling.availability(s.owner.id, s.org.id, branch.id, s.service.id, s.day)

    projection = Repo.get_by!(Projection, branch_id: branch.id, performer_id: p.id, day: s.day)

    assert :ok =
             Projection.perform(%Oban.Job{
               args: %{
                 "version" => 1,
                 "organization_id" => projection.organization_id,
                 "id" => projection.id,
                 "revision" => projection.revision
               }
             })

    first = selection(s, starts, p)
    assert {:ok, [id]} = book(s, "one", [first])
    assert Repo.reload!(projection).revision > projection.revision

    assert {:ok, %{slots: slots}} =
             Scheduling.availability(s.owner.id, s.org.id, branch.id, s.service.id, s.day)

    refute Enum.any?(slots, &(&1.starts_at == starts))
    assert {:error, {:unavailable, [_]}} = book(s, "other", [%{first | branch_id: branch.id}])
    assert {:ok, [^id]} = Bookings.cancel(s.owner.id, s.org.id, "remove", id, "customer request")
    assert {:ok, [_]} = book(s, "other", [%{first | branch_id: branch.id}])

    # The same UTC interval belongs to the next local day in the second branch.
    next = Date.add(s.day, 1)
    shift(s, p, %{starts_at: ~T[22:00:00], ends_at: ~T[23:59:00]})

    shift(
      s,
      p,
      %{weekday: Date.day_of_week(next), starts_at: ~T[00:00:00], ends_at: ~T[04:00:00]},
      branch
    )

    evening = moment(s, ~T[23:00:00])

    assert {:ok, %{slots: slots}} =
             Scheduling.availability(s.owner.id, s.org.id, branch.id, s.service.id, next)

    assert Enum.any?(slots, &(&1.starts_at == evening))
    projection = Repo.get_by!(Projection, branch_id: branch.id, performer_id: p.id, day: next)
    assert {:ok, [_]} = book(s, "evening", [selection(s, evening, p)])
    assert Repo.reload!(projection).revision > projection.revision

    assert {:ok, %{slots: slots}} =
             Scheduling.availability(s.owner.id, s.org.id, branch.id, s.service.id, next)

    refute Enum.any?(slots, &(&1.starts_at == evening))
  end

  test "lifecycle records four statuses and prevents invalid transitions" do
    s = studio()
    p = performer(s)
    shift(s, p)

    requests =
      Enum.map([~T[10:00:00], ~T[12:00:00], ~T[14:00:00]], &selection(s, moment(s, &1), p))

    assert {:ok, [confirmed, completed, absent]} = book(s, "statuses", requests)

    assert {:error, :too_early} =
             Bookings.no_show(s.owner.id, s.org.id, "early", confirmed, "not here")

    past = DateTime.add(DateTime.utc_now(), -2, :hour)

    Repo.update_all(from(b in Booking, where: b.id in ^[completed, absent]),
      set: [starts_at: past, ends_at: DateTime.add(past, 30, :minute)]
    )

    assert {:ok, [^completed]} =
             Bookings.complete(s.owner.id, s.org.id, "complete", completed, "attended")

    assert {:ok, [^absent]} =
             Bookings.no_show(s.owner.id, s.org.id, "absent", absent, "did not arrive")

    assert {:error, :invalid_transition} =
             Bookings.cancel(s.owner.id, s.org.id, "late", absent, "other reason")

    assert {:ok, [^confirmed]} =
             Bookings.cancel(s.owner.id, s.org.id, "cancel", confirmed, "schedule change")

    assert {:ok, [_, %{kind: :cancelled, reason: "schedule change", inserted_at: %DateTime{}}]} =
             Journal.booking_history(s.owner.id, s.org.id, confirmed)
  end

  test "client access requires a linked card, guest retry does not create other cards" do
    s = studio()
    p = performer(s)
    shift(s, p)
    public!(s)
    actor = account()
    scope = {:customer, actor.id}

    assert {:ok, own} =
             Customers.create_own(actor.id, s.org.id, s.branch.id, %{
               name: "Own card",
               phone: "+79991234568"
             })

    assert {:error, :not_found} = Journal.own_history(scope, s.org.id, s.customer.id)

    assert {:ok, [owned]} =
             Bookings.book_for_customer(scope, s.org.id, "own", own.id, [
               selection(s, moment(s, ~T[10:00:00]), p)
             ])

    assert {:ok, _} =
             Notes.create(s.owner.id, s.org.id, {:booking, owned}, %{body: "Private note"})

    assert {:ok, [row]} = Journal.own_history(scope, s.org.id, own.id)
    assert row.id == owned
    refute Map.has_key?(row, :comment)

    assert {:error, :not_found} =
             Bookings.cancel_own({:customer, account().id}, s.org.id, "alien", owned, "try")

    assert {:ok, [^owned]} =
             Bookings.cancel_own(scope, s.org.id, "own-cancel", owned, "changed plans")

    guest = %{name: "Guest", phone: "+79991234569"}
    requests = [selection(s, moment(s, ~T[12:00:00]), p)]

    assert {:error, :customer_exists} =
             Bookings.public_book(
               s.org.slug,
               "duplicate",
               %{guest | phone: s.customer.phone},
               requests
             )

    assert {:ok, [id]} = Bookings.public_book(s.org.slug, "guest", guest, requests)
    assert {:ok, [^id]} = Bookings.public_book(s.org.slug, "guest", guest, requests)
    assert %{customer_id: guest_id} = Repo.get!(Booking, id)

    assert %{initiator: "guest", actor_id: nil, changes: %{"phone" => %{}}} =
             Repo.get_by!(Ritmica.Audit,
               organization_id: s.org.id,
               subject_type: "customer",
               subject_id: guest_id,
               action: "customer.created"
             )

    assert {:ok, %{rows: [%{source: "visit", initiator: "guest"}]}} =
             Ritmica.Audit.overview(
               s.owner.id,
               s.org.id,
               %{subject_type: "booking", subject: id},
               nil
             )

    refute guest_id in [own.id, s.customer.id]
    assert count(s, Customer) == 3
    assert {:error, :not_found} = Journal.own_history(scope, s.org.id, guest_id)

    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [])
    assert {:ok, [^id]} = Bookings.public_book(s.org.slug, "guest", guest, requests)
    assert {:error, :block_disabled} = Bookings.public_book(s.org.slug, "new", guest, requests)
  end

  test "client cannot cancel or reschedule after the recorded cancellation deadline" do
    s = studio()
    p = performer(s)
    shift(s, p)
    public!(s)
    actor = account()
    scope = {:customer, actor.id}

    assert {:ok, own} =
             Customers.create_own(actor.id, s.org.id, s.branch.id, %{
               name: "Own",
               phone: "+79991234568"
             })

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               cancellation_notice_minutes: 14 * 1440
             })

    original = selection(s, moment(s, ~T[10:00:00]), p)
    assert {:ok, [id]} = Bookings.book_for_customer(scope, s.org.id, "own", own.id, [original])

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               cancellation_notice_minutes: 0
             })

    assert {:error, :deadline_passed} =
             Bookings.cancel_own(scope, s.org.id, "own-cancel", id, "changed plans")

    assert {:error, :deadline_passed} =
             Bookings.reschedule_own(
               scope,
               s.org.id,
               "own-move",
               id,
               selection(s, moment(s, ~T[12:00:00]), p)
             )

    assert %Booking{status: :confirmed} = Repo.get!(Booking, id)
  end

  test "journal, customer history and notes respect role, branch and organization" do
    s = studio()
    Ritmica.SchedulingFixtures.shared_space!(s, 6)
    p = performer(s)
    other = performer(s, "Other")
    second = add_branch(s)
    offer(s, other, second)
    shift(s, p)
    shift(s, other)
    shift(s, other, %{}, second)

    assert {:ok, [mine]} = book(s, "mine", [selection(s, moment(s, ~T[10:00:00]), p)])
    assert {:ok, [peer]} = book(s, "peer", [selection(s, moment(s, ~T[10:00:00]), other)])

    assert {:ok, [hidden]} =
             book(s, "hidden", [
               %{selection(s, moment(s, ~T[12:00:00]), other) | branch_id: second.id}
             ])

    actor = account()
    admin = account()
    grant(s.owner, s.org, actor, :performer, [s.branch, second])
    grant(s.owner, s.org, admin, :admin, [s.branch])
    assert {:ok, _} = Catalog.link_performer_account(s.owner.id, s.org.id, p.id, actor.id)

    assert {:ok, [%{booking: %{id: ^mine}, customer: customer, colors: %{status: :confirmed}}]} =
             Journal.list(actor.id, s.org.id, s.branch.id, s.day, :week)

    refute Map.has_key?(customer, :phone)

    assert {:ok, [%{booking: %{id: ^peer}}]} =
             Journal.list(admin.id, s.org.id, s.branch.id, s.day, :list, %{performer_id: other.id})

    assert {:error, :not_found} = Journal.list(admin.id, s.org.id, second.id, s.day, :day)
    assert {:ok, [%{id: ^mine}]} = Journal.customer_history(actor.id, s.org.id, s.customer.id)
    assert {:ok, admin_history} = Journal.customer_history(admin.id, s.org.id, s.customer.id)
    assert Enum.sort(Enum.map(admin_history, & &1.id)) == Enum.sort([mine, peer])
    assert {:error, :not_found} = Notes.list(admin.id, s.org.id, {:booking, hidden})
    assert {:error, :not_found} = Journal.booking_history(actor.id, s.org.id, peer)
    assert {:error, :not_found} = Bookings.cancel(actor.id, s.org.id, "outside", peer, "not mine")

    %{series: series, sessions: [session]} = series(s, p, [moment(s, ~T[16:00:00])])

    assert {:ok, [%{session: %{id: session_id}, remaining: 2}]} =
             Journal.sessions(actor.id, s.org.id, s.branch.id, s.day, :day)

    assert session_id == session.id

    assert {:ok, []} =
             Journal.sessions(actor.id, s.org.id, s.branch.id, s.day, :week, %{
               performer_id: other.id
             })

    assert {:ok, _} =
             Notes.create(admin.id, s.org.id, {:session, session.id}, %{body: "Session setup"})

    assert {:ok, _} =
             Notes.create(admin.id, s.org.id, {:series, series.id}, %{body: "Series setup"})

    assert {:ok, [%{body: "Session setup"}]} =
             Notes.list(actor.id, s.org.id, {:session, session.id})

    assert {:ok, [%{body: "Series setup"}]} = Notes.list(actor.id, s.org.id, {:series, series.id})

    foreign = studio("another-business")

    assert {:error, :forbidden} =
             Journal.list(admin.id, foreign.org.id, foreign.branch.id, s.day, :day)

    assert {:error, :not_found} =
             Journal.list(s.owner.id, s.org.id, foreign.branch.id, s.day, :day)
  end

  test "own-scoped admin sees only linked appointments and cannot move between employees" do
    s = studio("own-bookings")
    mine = performer(s)
    colleague = performer(s, "Peer")
    shift(s, mine)
    shift(s, colleague)
    actor = account()
    grant(s.owner, s.org, actor, :admin, [s.branch])
    {:ok, _} = Catalog.link_performer_account(s.owner.id, s.org.id, mine.id, actor.id)

    {:ok, :admin} =
      Ritmica.Identity.update_role(
        s.org.created_by_id,
        s.org.id,
        :admin,
        %{"data_scope" => "own"},
        :any
      )

    assert {:ok, roster} = Catalog.branch_performers(actor.id, s.org.id, s.branch.id)
    assert Enum.map(roster, & &1.id) == [mine.id]
    assert {:ok, {scheduled, _}} = Scheduling.work_schedule(actor.id, s.org.id, s.branch.id)
    assert Enum.map(scheduled, & &1.id) == [mine.id]

    assert {:ok, %{slots: slots}} =
             Scheduling.availability(actor.id, s.org.id, s.branch.id, s.service.id, s.day)

    assert Enum.uniq(Enum.map(slots, & &1.performer_id)) == [mine.id]

    {:ok, _} = Customers.update(s.owner.id, s.org.id, s.customer.id, %{performer_id: mine.id})
    for_user = selection(s, moment(s, ~T[10:00:00]), mine)
    for_peer = selection(s, moment(s, ~T[12:00:00]), colleague)
    {:ok, [own_id]} = book(s, "own-booking", [for_user])
    {:ok, [peer_id]} = book(s, "peer-booking", [for_peer])

    assert {:ok, [%{booking: %{id: ^own_id}}]} =
             Journal.list(actor.id, s.org.id, s.branch.id, s.day, :day)

    assert {:error, :not_found} =
             Bookings.cancel(actor.id, s.org.id, "cancel-peer", peer_id, "reason")

    assert {:error, :not_found} =
             Bookings.reschedule(actor.id, s.org.id, "move-peer", peer_id, for_user)

    peer_slot = %{for_peer | starts_at: moment(s, ~T[15:00:00])}

    assert {:error, {:unavailable, _}} =
             Bookings.reschedule(actor.id, s.org.id, "move-to-peer", own_id, peer_slot)

    assert {:error, {:unavailable, _}} =
             Bookings.book(actor.id, s.org.id, "book-peer", s.customer.id, [peer_slot])

    assert {:ok, [_]} =
             Bookings.reschedule(actor.id, s.org.id, "move-own", own_id, %{
               for_user
               | starts_at: moment(s, ~T[14:00:00])
             })

    assert {:ok, [_]} =
             Bookings.book(actor.id, s.org.id, "book-own", s.customer.id, [
               %{for_user | starts_at: moment(s, ~T[17:00:00])}
             ])

    assert {:error, :forbidden} =
             Ritmica.Scheduling.BookingEditor.create_category(actor.id, s.org.id, "Общая")

    assert {:error, :forbidden} =
             Ritmica.Scheduling.BookingSeries.save_template(actor.id, s.org.id, s.branch.id, %{})
  end

  defp new_customer(s) do
    {:ok, customer} =
      Customers.create(s.owner.id, s.org.id, s.branch.id, %{
        name: "Another",
        phone: "+79991234566"
      })

    customer
  end

  defp book(s, key, requests),
    do: Bookings.book(s.owner.id, s.org.id, key, s.customer.id, requests)

  defp count(s, schema),
    do: Repo.aggregate(from(r in schema, where: r.organization_id == ^s.org.id), :count)
end

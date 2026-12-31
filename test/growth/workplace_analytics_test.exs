defmodule Ritmica.WorkplaceAnalyticsTest do
  use Ritmica.DataCase, async: true
  import Ecto.Changeset, only: [change: 2]
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Bookings, Customers, Organizations, Payments, Reports}
  alias Ritmica.Organizations.Organization
  alias Ritmica.Payments.{Attempt, Pass, PassRenewals, Refund, Share, YooKassa}
  alias Ritmica.Reports.{Analytics, Staff}
  alias Ritmica.Scheduling.{AttendanceSheet, Booking, Event, Session}

  test "today counts only the current local day of each branch across midnight" do
    s = studio("dashboard-midnight")
    activate(s)
    east = %{s | branch: add_branch(s)}
    west_trainer = performer(s)
    east_trainer = performer(east, "East")
    shift(s, west_trainer)
    shift(east, east_trainer)
    book(s, west_trainer, s.customer.id, "west-today", ~T[10:00:00])
    book(east, east_trainer, s.customer.id, "east-yesterday", ~T[10:00:00])

    now = DateTime.new!(s.day, ~T[20:00:00], "Etc/UTC")
    assert {:ok, result} = Reports.today(s.owner.id, s.org.id, now)
    west_row = Enum.find(result.branches, &(&1.branch_id == s.branch.id))
    east_row = Enum.find(result.branches, &(&1.branch_id == east.branch.id))
    assert west_row.day == s.day
    assert east_row.day == Date.add(s.day, 1)
    assert west_row.visits == %{confirmed: 1}
    assert east_row.visits == %{}
    assert result.totals.visits == %{confirmed: 1}
  end

  test "next visit is the first available confirmed booking remaining today" do
    s = studio("dashboard-next")
    activate(s)
    trainer = performer(s)
    shift(s, trainer)

    [_, held, moved, cancelled, first, later] =
      for hour <- 9..14 do
        book(s, trainer, s.customer.id, "visit-#{hour}", Time.new!(hour, 0, 0))
      end

    update(held, payment_hold: true)
    update(later, rescheduled_from_id: moved.id)
    update(cancelled, status: :cancelled)
    tomorrow = %{s | day: Date.add(s.day, 1)}
    shift(tomorrow, trainer)
    book(tomorrow, trainer, s.customer.id, "tomorrow", ~T[10:00:00])

    assert {:ok, %{branches: [row]}} =
             Reports.today(s.owner.id, s.org.id, moment(s, ~T[09:30:00]))

    assert row.next_visit == %{id: first.id, starts_at: first.starts_at}

    assert {:ok, %{branches: [row]}} =
             Reports.today(s.owner.id, s.org.id, moment(s, ~T[15:00:00]))

    assert row.next_visit == nil
  end

  test "comparison and daily series reconcile two local zones, transferred visits and refunds" do
    s = studio("analytics-series")
    activate(s, [:payments])
    other = %{s | branch: add_branch(s)}
    trainer = performer(s)
    other_trainer = performer(other, "East")
    shift(s, trainer)
    shift(other, other_trainer)

    [paid, moved, held, cancelled, missed] =
      for {{hour, source}, i} <-
            Enum.with_index([
              {9, :guest},
              {10, :staff},
              {11, :guest},
              {12, :customer},
              {13, :staff}
            ]) do
        booking = book(s, trainer, s.customer.id, "analytics-#{i}", Time.new!(hour, 0, 0))
        update(booking, source: source)
      end

    {:ok, _} = Payments.charge(s.owner.id, s.org.id, "analytics-charge", [paid.id], :cash)
    share = Repo.get_by!(Share, booking_id: paid.id)
    attempt = Repo.get!(Attempt, share.attempt_id)
    refund(attempt, share.id, 10_000, "first")
    refund(attempt, share.id, 15_000, "second")

    successor = book(s, trainer, s.customer.id, "successor", ~T[14:00:00])
    update(moved, status: :cancelled)
    update(successor, rescheduled_from_id: moved.id)
    update(held, payment_hold: true)
    update(cancelled, status: :cancelled)
    update(missed, status: :no_show)

    prior = book(s, trainer, s.customer.id, "prior", ~T[15:00:00])
    update(prior, shift_days(prior, -1))

    east = book(other, other_trainer, s.customer.id, "east", ~T[09:00:00])
    local_midnight = moment(other, ~T[00:00:00])
    assert DateTime.to_date(local_midnight) == Date.add(s.day, -1)

    update(east,
      starts_at: local_midnight,
      ends_at: DateTime.add(local_midnight, 30, :minute),
      currency: "USD"
    )

    east2 = book(other, other_trainer, s.customer.id, "east-2", ~T[10:00:00])
    update(east2, currency: "USD")

    {:ok, _} =
      Payments.charge(s.owner.id, s.org.id, "analytics-charge-usd", [east.id, east2.id], :cash)

    east_share = Repo.get_by!(Share, booking_id: east.id)
    east_attempt = Repo.get!(Attempt, east_share.attempt_id)
    refund(east_attempt, nil, east_attempt.amount_minor, "all-shares")

    assert {:ok, overview} = read(s, {:network, :all})
    assert %{totals: totals, previous: previous, points: [point], sources: sources} = overview
    assert totals.visits == %{cancelled: 1, confirmed: 4, no_show: 1}
    assert previous.visits == %{confirmed: 1}
    assert overview.previous_days.first == Date.add(s.day, -1)
    assert sources == %{customer: 1, guest: 1, staff: 4}
    assert Enum.sum_by(overview.services, & &1.visits) == 6
    assert Enum.sum_by(overview.services, & &1.cancelled) == 1
    assert totals.revenue["RUB"].net_minor == 125_000
    assert totals.revenue["USD"].net_minor == 0
    assert totals.revenue["USD"].charged_minor == 300_000
    assert totals.revenue["USD"].refunded_minor == 300_000
    assert Map.drop(point, [:first, :last]) == totals

    assert {:ok, old} = Reports.network(s.owner.id, s.org.id, s.day, s.day)
    assert old.totals == totals

    assert {:ok, %{rows: staff}} =
             Staff.read(s.owner.id, s.org.id, :all, s.day, s.day, nil)

    west_staff = Enum.find(staff, &(&1.performer_id == trainer.id))
    east_staff = Enum.find(staff, &(&1.performer_id == other_trainer.id))
    assert west_staff.visits == %{cancelled: 1, confirmed: 2, no_show: 1}
    assert west_staff.revenue["RUB"].net_minor == 125_000
    assert east_staff.visits == %{confirmed: 2}
    assert east_staff.revenue["USD"].net_minor == 0

    assert {:ok, %{detail: %{rows: rows}}} = read(s, {:network, :all}, %{detail: :revenue})
    assert Enum.sort(Enum.map(rows, & &1.id)) == Enum.sort([paid.id, east.id, east2.id])

    assert Enum.sum_by(rows, &(get_in(&1.revenue, ["RUB", :net_minor]) |> Kernel.||(0))) ==
             125_000

    assert {:ok, %{detail: %{rows: [row]}}} =
             read(s, {:branch, s.branch.id}, %{detail: :visits, status: :cancelled})

    assert row.id == cancelled.id

    first = Date.add(s.day, -31)

    assert {:ok, %{points: points}} =
             Analytics.read(s.owner.id, s.org.id, {:network, :all}, first, s.day)

    assert hd(points).first == first
    assert List.last(points).last == s.day
    assert Enum.sum_by(points, &(Date.diff(&1.last, &1.first) + 1)) == 32

    opts = %{detail: :utilization}

    assert {:ok, %{detail: page1, totals: utilization}} =
             Analytics.read(s.owner.id, s.org.id, {:branch, s.branch.id}, first, s.day, opts)

    assert length(page1.rows) == 30
    assert page1.next

    assert {:ok, %{detail: page2, totals: ^utilization}} =
             Analytics.read(
               s.owner.id,
               s.org.id,
               {:branch, s.branch.id},
               first,
               s.day,
               Map.put(opts, :cursor, page1.next)
             )

    assert length(page2.rows) == 2
    assert page2.next == nil
    assert Date.diff(hd(page2.rows).day, List.last(page1.rows).day) == 1

    assert Enum.sum_by(page1.rows ++ page2.rows, & &1.occupied_minutes) ==
             utilization.occupied_minutes
  end

  test "finished groups count automatically and retain historical capacity snapshots" do
    s = studio("analytics-groups")
    activate(s, [:group_classes])
    trainer = performer(s)
    shift(s, trainer)

    %{sessions: [small, empty]} =
      series(s, trainer, Enum.map([~T[09:00:00], ~T[12:00:00]], &moment(s, &1)), 10)

    %{sessions: [large, open]} =
      series(s, trainer, Enum.map([~T[10:00:00], ~T[13:00:00]], &moment(s, &1)), 20)

    attendees = Enum.map(1..15, &person(s, &1))

    small_rows = enroll(s, small, Enum.take(attendees, 5))
    enroll(s, large, attendees)
    old_day = Date.add(s.day, -10)

    for session <- [small, large, empty, open] do
      update(session, shift_days(session, -10))
    end

    # Old snapshots must still take precedence over current capacity.
    update(Repo.get!(Session, small.id),
      capacity: 12,
      attendance_capacity: small.capacity,
      attendance_closed_at: DateTime.utc_now()
    )

    s = %{s | day: old_day}
    opts = %{detail: :groups, trainer: trainer.id}
    assert {:ok, %{groups: group}} = read(s, {:branch, s.branch.id}, opts)
    assert %{visits: 20, seats: 60, completed: 4} = group.summary
    assert Decimal.round(Decimal.mult(Reports.ratio(20, 60), 100), 1) == Decimal.new("33.3")
    assert Enum.find(group.detail.rows, &(&1.id == open.id)).seats == 20

    assert {:ok, %{rows: [%{visits: %{completed: 20}}]}} =
             Staff.read(s.owner.id, s.org.id, :all, old_day, old_day, trainer.id)

    assert {:error, :not_found} =
             read(s, {:branch, s.branch.id}, %{opts | trainer: trainer.id + 1_000_000})

    [attendee | _] = small_rows
    attendee = update(attendee, attendance: :waiting, status: :confirmed)
    assert {:ok, %{groups: %{summary: %{visits: 20}}}} = read(s, {:branch, s.branch.id}, opts)

    assert {:ok, _} =
             AttendanceSheet.correct(
               s.owner.id,
               s.org.id,
               small.id,
               attendee.id,
               attendee.revision,
               :absent,
               "Ошибочная отметка"
             )

    event = Repo.get_by!(Event, booking_id: attendee.id, kind: :attendance_changed)
    assert event.reason == "Ошибочная отметка"

    assert {:ok, %{groups: %{summary: %{visits: 19, seats: 60}}}} =
             read(s, {:branch, s.branch.id}, opts)

    other_admin = account("Another branch admin")
    grant(s.owner, s.org, other_admin, :admin, [add_branch(s)])
    corrected = Repo.reload!(attendee)
    assert corrected.revision > attendee.revision

    assert {:error, :not_found} =
             AttendanceSheet.correct(
               other_admin.id,
               s.org.id,
               small.id,
               attendee.id,
               corrected.revision,
               :arrived,
               "Неявка отменена"
             )

    assert {:error, :stale_selection} =
             AttendanceSheet.correct(
               s.owner.id,
               s.org.id,
               small.id,
               attendee.id,
               attendee.revision,
               :arrived,
               "Неявка отменена"
             )

    assert {:ok, _} =
             AttendanceSheet.correct(
               s.owner.id,
               s.org.id,
               small.id,
               attendee.id,
               corrected.revision,
               :arrived,
               "Неявка отменена"
             )

    assert {:ok, %{groups: %{summary: %{visits: 20}}}} = read(s, {:branch, s.branch.id}, opts)
  end

  test "returning customers are deduplicated across branches and names are permission scoped" do
    s = studio("analytics-customers")
    activate(s)
    t = performer(s)
    shift(s, t)
    east = %{s | branch: add_branch(s)}
    east_trainer = performer(east, "East")
    shift(east, east_trainer)

    second = person(s, 1)
    returning = person(s, 2)
    first_at_east = book(east, east_trainer, returning.id, "historical", ~T[09:00:00])

    update(
      first_at_east,
      shift_days(first_at_east, -11) ++ [status: :completed]
    )

    for {customer, i} <-
          Enum.with_index([s.customer.id, second.id, returning.id, returning.id], 10) do
      visit = book(s, t, customer, "audience-#{i}", Time.new!(i, 0, 0))
      update(visit, shift_days(visit, -10))
    end

    person_without_mark = person(s, 3)

    visit = book(s, t, person_without_mark.id, "unmarked", ~T[14:00:00])
    update(visit, shift_days(visit, -10) ++ [status: :completed])
    past = %{s | day: Date.add(s.day, -10)}

    assert {:ok, %{audience: branch}} = read(past, {:branch, s.branch.id}, %{detail: :audience})
    assert %{new: %{customers: 4, visits: 5}, returning: %{customers: 0, visits: 0}} = branch
    assert length(branch.detail.rows) == 4
    assert {:ok, %{audience: network}} = read(past, {:network, :all}, %{detail: :audience})
    assert %{new: %{customers: 3, visits: 3}, returning: %{customers: 1, visits: 2}} = network
    assert Enum.count(network.detail.rows, & &1.returning) == 1

    outside = person(east, 4)

    other = book(s, t, outside.id, "visiting-from-another-branch", ~T[15:00:00])
    update(other, shift_days(other, -10))

    admin = account("Branch admin")
    grant(s.owner, s.org, admin, :admin, [s.branch])

    assert {:ok, %{audience: %{detail: %{rows: visible}, new: %{customers: 5}}}} =
             Analytics.read(admin.id, s.org.id, {:branch, s.branch.id}, past.day, past.day, %{
               detail: :audience
             })

    assert length(visible) == 5
    assert Enum.any?(visible, &(&1.name == outside.name and &1.branch_id == s.branch.id))
    refute Enum.any?(visible, &(&1.id == outside.id))
    refute Enum.any?(visible, &Map.has_key?(&1, :phone))

    assert {:error, :forbidden} =
             Analytics.read(admin.id, s.org.id, {:network, :all}, past.day, past.day, %{
               detail: :audience
             })
  end

  test "an explicitly linked paid renewal qualifies once and only after the observation window" do
    s = studio("analytics-renewals")
    activate(s, [:payments, :passes_and_gift_cards])

    {:ok, store} =
      Payments.register_store(s.operator.id, s.org.id, %{
        provider: "yookassa",
        account_ref: "123",
        mode: :test,
        secret_ref: "RITMICA_PAYMENT_SECRET_TEST"
      })

    store = update(store, active: true)

    now = DateTime.utc_now()
    expiry = DateTime.add(now, -2, :day)

    Repo.get!(Organization, s.org.id)
    |> update(renewal_tracking_since: DateTime.add(now, -90, :day))

    terms = %{visits: 3, service_id: s.service.id, expires_at: expiry}

    old_attempt = start_pass(s, store, "original", terms)
    predecessor = settle_pass(old_attempt, store)

    assert {:ok, [choice]} =
             PassRenewals.options(s.owner.id, s.org.id, s.branch.id, s.customer.id, s.service.id)

    assert choice.id == predecessor.id

    terms =
      %{terms | expires_at: DateTime.add(now, 30, :day)}
      |> Map.put(:renewed_from_id, predecessor.id)

    sale = start_pass(s, store, "renewal", terms)
    assert start_pass(s, store, "renewal", terms).id == sale.id

    assert {:error, :invalid_renewal} =
             Payments.start_pass_sale(
               s.owner.id,
               s.org.id,
               "duplicate",
               s.customer.id,
               store.id,
               20_000,
               terms
             )

    next = settle_pass(sale, store)
    assert next.renewed_from_id == predecessor.id
    assert settle_pass(sale, store).id == next.id

    opts = %{detail: :renewals}

    assert {:ok, %{renewals: %{summary: %{expired: 1, mature: 0, renewed: 0, waiting: 1}}}} =
             read(%{s | day: DateTime.to_date(expiry)}, {:network, :all}, opts)

    mature_expiry = DateTime.add(now, -32, :day)
    predecessor = update(predecessor, expires_at: mature_expiry)
    update(next, inserted_at: DateTime.add(now, -31, :day))
    mature = %{s | day: DateTime.to_date(mature_expiry)}

    assert {:ok, %{renewals: %{summary: %{mature: 1, renewed: 1}, detail: %{rows: [row]}}}} =
             read(mature, {:network, :all}, opts)

    assert row.next_attempt_id == sale.id

    east = add_branch(s)

    assert {:ok, %{renewals: %{summary: %{expired: 0}, detail: %{rows: []}}}} =
             read(mature, {:network, [east.id]}, opts)

    refund(sale, nil, 1_000, "refund")

    assert {:ok,
            %{renewals: %{summary: %{mature: 1, renewed: 0}, detail: %{rows: [%{next_id: nil}]}}}} =
             read(mature, {:network, :all}, opts)

    assert {:error, :forbidden} = read(mature, {:branch, s.branch.id}, opts)

    # A returned sale stays in the historical chain and can be replaced inside the window.
    update(predecessor, expires_at: expiry)
    replacement = start_pass(s, store, "replacement-after-refund", terms)
    assert settle_pass(replacement, store).renewed_from_id == predecessor.id
  end

  defp activate(s, blocks \\ []),
    do: Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll | blocks])

  defp read(s, scope, filters \\ %{}),
    do: Analytics.read(s.owner.id, s.org.id, scope, s.day, s.day, filters)

  defp book(s, trainer, customer, key, time) do
    {:ok, [id]} =
      Bookings.book(s.owner.id, s.org.id, key, customer, [selection(s, moment(s, time), trainer)])

    Repo.get!(Booking, id)
  end

  defp enroll(s, session, attendees) do
    for customer <- attendees do
      {:ok, [id]} =
        Bookings.book(s.owner.id, s.org.id, "group:#{session.id}:#{customer.id}", customer.id, [
          %{branch_id: s.branch.id, session_id: session.id}
        ])

      booking = Repo.get!(Booking, id)
      update(booking, shift_days(booking, -10) ++ [attendance: :arrived, status: :completed])
    end
  end

  defp person(s, index) do
    {:ok, customer} =
      Customers.create(s.owner.id, s.org.id, s.branch.id, %{
        name: "Visitor #{index}",
        phone: "+7999234#{String.pad_leading(to_string(index), 4, "0")}"
      })

    customer
  end

  defp shift_days(row, offset),
    do: [
      starts_at: DateTime.add(row.starts_at, offset, :day),
      ends_at: DateTime.add(row.ends_at, offset, :day)
    ]

  defp update(row, values), do: row |> change(values) |> Repo.update!()

  defp refund(attempt, share, amount, operation) do
    Repo.insert!(%Refund{
      organization_id: attempt.organization_id,
      attempt_id: attempt.id,
      share_id: share,
      amount_minor: amount,
      reference: Ecto.UUID.generate(),
      operation: operation,
      reason: "Report fixture",
      status: :succeeded
    })
  end

  defp start_pass(s, store, key, terms) do
    {:ok, checkout} =
      Payments.start_pass_sale(s.owner.id, s.org.id, key, s.customer.id, store.id, 20_000, terms)

    Repo.get!(Attempt, checkout.id)
  end

  defp settle_pass(attempt, store) do
    {:ok, _} =
      Payments.settle(attempt, %{
        "id" => "analytics-#{attempt.id}",
        "status" => "succeeded",
        "test" => true,
        "amount" => YooKassa.amount(attempt.amount_minor, attempt.currency),
        "recipient" => %{"account_id" => store.account_ref},
        "metadata" => %{"ritmica_attempt" => attempt.reference}
      })

    Repo.get_by!(Pass, attempt_id: attempt.id)
  end
end

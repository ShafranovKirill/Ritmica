defmodule Ritmica.BookingEditorTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures
  import Ecto.Query
  alias Ritmica.Bookings
  alias Ritmica.Notifications.{Delivery, Rule}
  alias Ritmica.Scheduling.{Booking, BookingEditor, Event, Occupancy, Visit}

  setup do
    s = studio("individual-editor")
    p = performer(s)
    shift(s, p)
    %{s: s, req: selection(s, moment(s, ~T[10:00:00]), p)}
  end

  test "independent visits reserve a space and can change it without replacing the visit", %{
    s: s,
    req: req
  } do
    assert {:ok, [id]} =
             BookingEditor.create(s.owner.id, s.org.id, "space-first", s.customer.id, [req])

    booked = Repo.get!(Booking, id)
    assert is_integer(booked.space_id)

    room =
      %Ritmica.Spaces.Space{
        organization_id: s.org.id,
        branch_id: s.branch.id,
        draft_key: "editor-second-room",
        position: 2
      }
      |> Ritmica.Spaces.Space.changeset(%{name: "Second room"}, s.branch)
      |> Repo.insert!()

    assert {:ok, [^id]} =
             BookingEditor.update(
               s.owner.id,
               s.org.id,
               "space-change",
               id,
               booked.revision,
               s.customer.id,
               Map.merge(req, %{space_id: room.id, admin_space_required: true})
             )

    assert %{space_id: room_id, occupancy_id: occupancy_id, rescheduled_from_id: nil} =
             Repo.get!(Booking, id)

    event = Repo.one!(from(e in Event, where: e.booking_id == ^id and e.kind == :details_changed))
    assert event.audit_changes["space_id"] == %{"after" => room.id}

    assert {:ok, detail} = Ritmica.Audit.detail(s.owner.id, s.org.id, "visit", event.id)
    assert detail.actor_id == s.owner.id
    assert detail.branch == s.branch.id
    refute Map.has_key?(detail.space_names, booked.space_id)
    assert detail.space_names[room.id] == "Second room"

    assert room_id == room.id
    assert occupancy_id == booked.occupancy_id
    assert {:ok, %{room: "Second room"}} = Visit.get(s.owner.id, s.org.id, id)

    other = performer(s, "Other trainer")
    shift(s, other)

    conflict = %{req | performer_id: other.id} |> Map.put(:space_id, room.id)

    assert {:error, {:space, _}} =
             BookingEditor.create(s.owner.id, s.org.id, "space-conflict", s.customer.id, [
               conflict
             ])

    assert Repo.get!(Booking, id).status == :confirmed

    current = Repo.get!(Booking, id)
    moved = %{req | starts_at: moment(s, ~T[13:00:00])} |> Map.put(:space_id, booked.space_id)

    assert {:ok, [_replacement]} =
             BookingEditor.update(
               s.owner.id,
               s.org.id,
               "space-and-time-change",
               id,
               current.revision,
               s.customer.id,
               moved
             )

    movement = Repo.one!(from(e in Event, where: e.booking_id == ^id and e.kind == :rescheduled))
    assert {:ok, detail} = Ritmica.Audit.detail(s.owner.id, s.org.id, "visit", movement.id)
    assert detail.actor_id == s.owner.id
    assert detail.branch == s.branch.id
    assert detail.changes["space_id"] == %{"after" => booked.space_id}
    assert detail.space_names == %{booked.space_id => "Основной зал"}
    assert detail.changes["starts_at"] == %{"after" => DateTime.to_iso8601(moved.starts_at)}
  end

  test "custom interval and technical break reserve capacity across staff and public paths", %{
    s: s,
    req: req
  } do
    request = Map.merge(req, %{duration_minutes: 70, buffer_after_minutes: 20})

    assert {:ok, [id]} =
             BookingEditor.create(s.owner.id, s.org.id, "first", s.customer.id, [request])

    b = Repo.get!(Booking, id)
    assert DateTime.diff(b.ends_at, b.starts_at, :minute) == 70
    o = Repo.get!(Occupancy, b.occupancy_id)
    assert DateTime.diff(o.ends_at, b.ends_at, :minute) == 20

    assert {:error, {:unavailable, [_]}} =
             Bookings.book(s.owner.id, s.org.id, "collision", s.customer.id, [
               %{req | starts_at: moment(s, ~T[11:15:00])}
             ])

    assert {:ok, [replacement]} =
             Bookings.staff_reschedule(s.owner.id, s.org.id, "move", id, b.revision, %{
               req
               | starts_at: moment(s, ~T[13:00:00])
             })

    moved = Repo.get!(Booking, replacement)
    assert moved.terms["duration_minutes"] == 70
    assert moved.terms["buffer_after_minutes"] == 20

    assert {:ok, history} =
             Ritmica.Scheduling.Journal.editor_history(s.owner.id, s.org.id, replacement)

    assert [%Event{change: %{"snapshot" => initial}}, %Event{change: %{"snapshot" => next}}] =
             Enum.filter(history, &(&1.kind == :confirmed))

    assert initial["starts_at"] == DateTime.to_iso8601(b.starts_at)
    assert initial["duration_minutes"] == 70
    assert initial["performer_name"] == "Trainer"
    assert initial["attendance"] == "waiting"
    assert next["starts_at"] == DateTime.to_iso8601(moved.starts_at)

    assert {:ok, [public_request]} =
             Ritmica.Scheduling.BookingAllocation.normalize_requests([request], :guest)

    refute Map.has_key?(public_request, :duration_minutes)

    assert {:error, :invalid_selection} =
             BookingEditor.create(s.owner.id, s.org.id, "bad", s.customer.id, [
               %{request | buffer_after_minutes: nil}
             ])
  end

  test "the assigned employee can move an existing visit without opening its customer's card", %{
    s: s,
    req: req
  } do
    employee = account("Trainer")
    grant(s.owner, s.org, employee, :performer, [s.branch])

    {:ok, _} =
      Ritmica.Catalog.link_performer_account(s.owner.id, s.org.id, req.performer_id, employee.id)

    {:ok, [id]} =
      BookingEditor.create(s.owner.id, s.org.id, "assigned-by-owner", s.customer.id, [req])

    booked = Repo.get!(Booking, id)
    moved = %{req | starts_at: moment(s, ~T[13:00:00])}
    assert {:error, :not_found} = Ritmica.Customers.get(employee.id, s.org.id, s.customer.id)

    {:ok, other} =
      Ritmica.Customers.create(s.owner.id, s.org.id, s.branch.id, %{
        name: "Other",
        phone: "+79991234566"
      })

    assert {:error, :not_found} =
             BookingEditor.update(
               employee.id,
               s.org.id,
               "other-customer",
               id,
               booked.revision,
               other.id,
               moved
             )

    assert {:ok, [_]} =
             BookingEditor.update(
               employee.id,
               s.org.id,
               "move-assigned",
               id,
               booked.revision,
               s.customer.id,
               moved
             )
  end

  test "editing an appointment preserves a duration between the five-minute presets", %{
    s: s,
    req: req
  } do
    request = Map.put(req, :duration_minutes, 47)

    assert {:ok, [id]} =
             BookingEditor.create(s.owner.id, s.org.id, "create-47", s.customer.id, [request])

    booked = Repo.get!(Booking, id)
    moved = %{request | starts_at: moment(s, ~T[13:00:00])}

    assert {:ok, [replacement]} =
             BookingEditor.update(
               s.owner.id,
               s.org.id,
               "move-47",
               id,
               booked.revision,
               s.customer.id,
               moved
             )

    booking = Repo.get!(Booking, replacement)
    assert DateTime.diff(booking.ends_at, booking.starts_at, :minute) == 47
  end

  test "categories, visitor, reminders and color persist with revision and transactional history",
       %{s: s, req: req} do
    {:ok, _} = Ritmica.Notifications.configure(s.owner.id, s.org.id, :reminder, :email, true, 30)
    assert {:ok, "VIP"} = BookingEditor.create_category(s.owner.id, s.org.id, "VIP")
    assert {:ok, ["VIP"]} = BookingEditor.categories(s.owner.id, s.org.id)

    request =
      Map.merge(req, %{
        editor_fields: %{
          "color" => "#AABBCC",
          "categories" => ["VIP"],
          "visitor_name" => "Лев",
          "email_reminder_hours" => 12,
          "confirmation" => true
        }
      })

    assert {:ok, [id]} =
             BookingEditor.create(s.owner.id, s.org.id, "first", s.customer.id, [request])

    b = Repo.get!(Booking, id)
    assert {:ok, %{editor_fields: fields}} = Visit.get(s.owner.id, s.org.id, id)
    assert fields == request.editor_fields

    [delivery] =
      Repo.all(
        from(d in Delivery,
          join: r in Rule,
          on: r.id == d.rule_id,
          where: r.organization_id == ^s.org.id
        )
      )

    assert DateTime.diff(b.starts_at, delivery.due_at, :hour) == 12

    update = %{
      request
      | editor_fields:
          Map.merge(fields, %{"visitor_name" => "Анна", "email_reminder_hours" => 24})
    }

    assert {:ok, [^id]} =
             BookingEditor.update(
               s.owner.id,
               s.org.id,
               "edit",
               id,
               b.revision,
               s.customer.id,
               update
             )

    assert Repo.get!(Booking, id).revision > b.revision

    assert Repo.exists?(
             from(e in Event, where: e.booking_id == ^id and e.kind == :details_changed)
           )

    assert DateTime.diff(b.starts_at, Repo.get!(Delivery, delivery.id).due_at, :hour) == 24

    assert {:ok, [^id]} =
             BookingEditor.update(
               s.owner.id,
               s.org.id,
               "edit",
               id,
               b.revision,
               s.customer.id,
               update
             )

    assert {:error, {:stale, _}} =
             BookingEditor.update(
               s.owner.id,
               s.org.id,
               "stale",
               id,
               b.revision,
               s.customer.id,
               update
             )
  end

  test "guest and customer requests cannot override duration, occupancy or editor metadata", %{
    s: s,
    req: req
  } do
    public!(s)

    attrs =
      Map.merge(req, %{
        duration_minutes: 5,
        buffer_after_minutes: 0,
        editor_fields: %{"color" => "#abcdef"}
      })

    actor = account()
    scope = {:customer, actor.id}

    {:ok, customer} =
      Ritmica.Customers.create_own(actor.id, s.org.id, s.branch.id, %{
        name: "Client",
        phone: s.customer.phone
      })

    assert {:ok, [id]} =
             Bookings.book_for_customer(scope, s.org.id, "client", customer.id, [attrs])

    assert {:ok, [moved]} =
             Bookings.reschedule_own(scope, s.org.id, "move", id, %{
               attrs
               | starts_at: moment(s, ~T[13:00:00])
             })

    assert {:ok, [guest]} =
             Bookings.public_book(
               s.org.slug,
               "guest",
               %{name: "Guest", phone: s.customer.phone},
               [attrs]
             )

    for booking_id <- [id, moved, guest] do
      booking = Repo.get!(Booking, booking_id)
      assert DateTime.diff(booking.ends_at, booking.starts_at, :minute) == 30
      assert booking.terms["buffer_after_minutes"] == 15
      assert booking.editor_fields == %{}
    end
  end

  test "only scoped staff can edit and zero hours disables the channel reminder", %{
    s: s,
    req: req
  } do
    second = add_branch(s)
    staff = account("Administrator")
    grant(s.owner, s.org, staff, :admin, [second])
    {:ok, rule} = Ritmica.Notifications.configure(s.owner.id, s.org.id, :reminder, :sms, true, 30)
    attrs = Map.put(req, :editor_fields, %{"other_reminder_hours" => 0, "confirmation" => false})

    assert {:ok, [id]} =
             BookingEditor.create(s.owner.id, s.org.id, "create", s.customer.id, [attrs])

    booking = Repo.get!(Booking, id)
    delivery = Repo.get_by!(Delivery, rule_id: rule.id)
    assert delivery.status == :skipped
    update = %{attrs | editor_fields: %{"other_reminder_hours" => 2, "confirmation" => false}}

    assert {:error, :not_found} =
             BookingEditor.update(
               staff.id,
               s.org.id,
               "forbidden",
               id,
               booking.revision,
               s.customer.id,
               update
             )

    assert {:ok, [^id]} =
             BookingEditor.update(
               s.owner.id,
               s.org.id,
               "enable",
               id,
               booking.revision,
               s.customer.id,
               update
             )

    assert Repo.get!(Delivery, delivery.id).status == :pending
    assert :ok = Ritmica.Notifications.process(s.org.id, delivery.id)
    assert Repo.get!(Delivery, delivery.id).status == :skipped
  end

  test "an editor without note privilege cannot combine a metadata change with a permitted move",
       %{s: s, req: req} do
    staff = account("Scheduling admin")
    grant(s.owner, s.org, staff, :admin, [s.branch])

    {:ok, :admin} =
      Ritmica.Identity.update_role(
        s.org.created_by_id,
        s.org.id,
        :admin,
        %{"visit_comment" => false},
        :any
      )

    {:ok, [id]} = BookingEditor.create(s.owner.id, s.org.id, "create", s.customer.id, [req])
    booking = Repo.get!(Booking, id)
    changed = Map.merge(req, %{starts_at: moment(s, ~T[13:00:00]), comment: "changed"})

    assert {:error, :forbidden} =
             BookingEditor.update(
               staff.id,
               s.org.id,
               "edit",
               id,
               booking.revision,
               s.customer.id,
               changed
             )

    assert Repo.get!(Booking, id).starts_at == booking.starts_at
  end

  test "journal rolls back the new customer and occupancy on a bad repeat and replays once", %{
    s: s,
    req: req
  } do
    ctx = %{actor: s.owner.id, organization: s.org, branch: s.branch, visit: nil}
    input = {:new, %{"name" => "Journal customer", "phone" => "+79991117722"}}

    save = fn request, series ->
      Bookings.save_journal_entry(ctx, input, "journal-atomic", request, series, nil, nil)
    end

    assert {:error, {:unavailable, _}} =
             save.(req, %{"series_enabled" => "true", "series_count" => "1"})

    refute Repo.get_by(Ritmica.Customers.Customer, name: "Journal customer")
    refute Repo.exists?(Booking)
    refute Repo.exists?(Occupancy)
    assert {:ok, id} = save.(req, %{})
    assert {:ok, ^id} = save.(req, %{})

    assert {:error, :idempotency_conflict} =
             save.(%{req | starts_at: DateTime.add(req.starts_at, 3600)}, %{})

    assert Repo.aggregate(Booking, :count) == 1
  end

  test "failed waitlist addition leaves no new contact and rejects another location", %{s: s} do
    input = {:new, %{"name" => "Waitlist customer", "phone" => "+79991117733"}}
    attrs = %{"service_id" => s.service.id, "from_date" => Date.add(s.day, 1), "to_date" => s.day}

    assert {:error, :invalid_selection} =
             Ritmica.Waitlist.add_entry(
               s.owner.id,
               s.org.id,
               s.branch.id,
               input,
               attrs,
               "bad-range"
             )

    refute Repo.get_by(Ritmica.Customers.Customer, name: "Waitlist customer")
    other = studio("foreign-queue")

    assert {:error, _} =
             Ritmica.Waitlist.add_entry(
               s.owner.id,
               s.org.id,
               other.branch.id,
               input,
               attrs,
               "foreign"
             )

    refute Repo.get_by(Ritmica.Customers.Customer, name: "Waitlist customer")
  end
end

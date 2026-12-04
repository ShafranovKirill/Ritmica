defmodule Ritmica.AdminVisitTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures

  alias Ritmica.Bookings
  alias Ritmica.Scheduling.{Booking, Journal, Visit}

  test "comment operations authorize before replay and reject a stale revision" do
    studio = studio("admin-visit")
    trainer = performer(studio)
    shift(studio, trainer)

    assert {:ok, [id]} =
             Ritmica.Bookings.book(
               studio.owner.id,
               studio.org.id,
               "initial",
               studio.customer.id,
               [selection(studio, moment(studio, ~T[10:00:00]), trainer)]
             )

    admin = account("Administrator")
    grant(studio.owner, studio.org, admin, :admin, [studio.branch])

    org = studio.org.id
    assert {:ok, %{revision: 1, comment: nil, customer: customer}} = Visit.get(admin.id, org, id)
    refute Map.has_key?(customer, :phone)

    assert {:ok, %{"revision" => 2} = result} =
             Visit.change_comment(admin.id, org, id, 1, "comment-save", "Придёт раньше")

    assert {:ok, ^result} =
             Visit.change_comment(admin.id, org, id, 1, "comment-save", "Придёт раньше")

    assert {:error, :idempotency_conflict} =
             Visit.change_comment(admin.id, org, id, 1, "comment-save", "Другое")

    assert {:error, {:stale, %{"revision" => 2}}} =
             Visit.change_comment(studio.owner.id, org, id, 1, "other-editor", "Другое")

    assert {:ok, ^result} =
             Visit.change_comment(admin.id, org, id, 2, "unchanged", "Придёт раньше")

    assert {:ok, [%{kind: :confirmed}, %{kind: :comment_changed, actor_id: admin_id}]} =
             Journal.booking_history(admin.id, org, id)

    assert admin_id == admin.id

    other = business(studio.operator, "other-admin-visit")
    assert {:error, :not_found} = Visit.get(other.owner.id, other.org.id, id)

    assert {:ok, _} = Ritmica.Identity.revoke_member(studio.owner.id, org, admin.id)

    assert {:error, :forbidden} =
             Visit.change_comment(admin.id, org, id, 1, "comment-save", "Придёт раньше")

    assert {:ok, [^id]} = Bookings.cancel(studio.owner.id, org, "cancel", id, "Studio closed")
    assert %Booking{revision: 3, status: :cancelled} = Repo.get!(Booking, id)

    assert {:error, :command_unavailable} =
             Visit.change_comment(studio.owner.id, org, id, 3, "after-cancel", nil)
  end

  test "the early arrival mark leaves booking active and advances the same revision" do
    s = studio("admin-arrival")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, [id]} =
             Bookings.book(s.owner.id, s.org.id, "arrival", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    assert {:error, :command_unavailable} =
             Visit.mark_attendance(s.owner.id, s.org.id, id, 1, "wrong-day", :arrived)

    now = DateTime.utc_now()
    booking = Repo.get!(Booking, id)
    local = DateTime.shift_zone!(now, s.branch.time_zone)
    start = DateTime.add(now, 60, :second)

    start =
      if DateTime.to_date(DateTime.shift_zone!(start, s.branch.time_zone)) ==
           DateTime.to_date(local), do: start, else: now

    assert {:ok, booking} =
             Repo.update(
               Ecto.Changeset.change(booking,
                 starts_at: start,
                 ends_at: DateTime.add(now, 30, :minute)
               )
             )

    assert {:ok, %{"attendance" => "arrived", "status" => "confirmed", "revision" => current}} =
             Visit.mark_attendance(
               s.owner.id,
               s.org.id,
               id,
               booking.revision,
               "arrived",
               :arrived
             )

    assert current == booking.revision + 1

    assert %Booking{
             status: :confirmed,
             attendance: :arrived,
             attendance_actor_id: id_from_history
           } =
             Repo.get!(Booking, id)

    assert id_from_history == s.owner.id
  end

  test "a group participant cannot be restored into a seat assigned to another customer" do
    s = studio("correction-group")
    trainer = performer(s)
    shift(s, trainer)
    start = moment(s, ~T[10:00:00])
    %{sessions: [session]} = series(s, trainer, [start], 1)
    selection = %{branch_id: s.branch.id, session_id: session.id}
    actor = s.owner.id
    org = s.org.id

    assert {:ok, [id]} =
             Bookings.book(actor, org, "first-participant", s.customer.id, [selection])

    booking = Repo.get!(Booking, id)
    now = DateTime.utc_now()

    assert {:ok, _} =
             Repo.update(
               Ecto.Changeset.change(booking, starts_at: DateTime.add(now, -60, :second))
             )

    assert {:ok, [^id]} = Bookings.no_show(actor, org, "participant-absent", id, "Absent")

    assert {:ok, new_customer} =
             Ritmica.Customers.create(actor, org, s.branch.id, %{
               name: "Replacement",
               phone: "+79991234568"
             })

    assert {:ok, [_]} =
             Bookings.book(actor, org, "replacement-participant", new_customer.id, [selection])

    revision = Repo.get!(Booking, id).revision

    assert {:ok, %{token: token}} =
             Bookings.preview_correction(actor, org, id, revision, :confirmed)

    :ok = Phoenix.PubSub.subscribe(Ritmica.PubSub, Visit.topic(org, id))

    assert {:error, :unavailable} =
             Bookings.correct(
               actor,
               org,
               id,
               revision,
               :confirmed,
               "Arrived late",
               "restore-participant",
               token
             )

    assert %Booking{status: :no_show, revision: ^revision} = Repo.get!(Booking, id)
    refute_received :visit_changed

    assert {:ok, [%{kind: :confirmed}, %{kind: :no_show}]} =
             Journal.booking_history(actor, org, id)
  end
end

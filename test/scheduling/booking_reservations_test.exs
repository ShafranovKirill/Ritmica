defmodule Ritmica.BookingReservationsTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.Bookings
  alias Ritmica.Scheduling.{Booking, BookingReservations, Occupancy}

  setup do
    s = studio("series-reserves")
    staff = performer(s)
    shift(s, staff)
    first = selection(s, moment(s, ~T[10:00:00]), staff)
    assert {:ok, [id]} = Bookings.book(s.owner.id, s.org.id, "base", s.customer.id, [first])
    later = %{first | starts_at: moment(s, ~T[12:00:00])}
    %{s: s, first: first, later: later, parent: id}
  end

  test "an empty slot occupies the calendar without a customer visit and can be released", %{
    s: s,
    later: later,
    parent: parent
  } do
    assert {:ok, [id]} =
             BookingReservations.create(s.owner.id, s.org.id, "reserve", parent, [later])

    assert {:ok, [^id]} =
             BookingReservations.create(s.owner.id, s.org.id, "reserve", parent, [later])

    assert Repo.aggregate(Booking, :count) == 1

    assert {:ok, [%{reservation: %{id: ^id}, trainer: "Trainer", service: "Pilates"}]} =
             BookingReservations.list(s.owner.id, s.org.id, s.branch.id, s.day, 1, %{})

    assert {:ok, []} =
             BookingReservations.list(s.owner.id, s.org.id, s.branch.id, s.day, 1, %{
               payment_status: "paid"
             })

    assert {:error, {:unavailable, [_]}} =
             Bookings.book(s.owner.id, s.org.id, "overlap", s.customer.id, [later])

    assert {:error, _} =
             BookingReservations.cancel(s.owner.id, s.org.id, s.branch.id + 100, id, "no-access")

    assert {:ok, [^id]} =
             BookingReservations.cancel(s.owner.id, s.org.id, s.branch.id, id, "release")

    assert {:ok, [^id]} =
             BookingReservations.cancel(s.owner.id, s.org.id, s.branch.id, id, "release")

    assert {:ok, []} = BookingReservations.list(s.owner.id, s.org.id, s.branch.id, s.day, 1, %{})
    assert {:ok, [_]} = Bookings.book(s.owner.id, s.org.id, "released", s.customer.id, [later])
  end

  test "failed conversion restores the hold; successful conversion can be replayed", %{
    s: s,
    first: first,
    later: later,
    parent: parent
  } do
    assert {:ok, [id]} =
             BookingReservations.create(s.owner.id, s.org.id, "reserve", parent, [later])

    assert {:error, {:unavailable, [_]}} =
             BookingReservations.convert(
               s.owner.id,
               s.org.id,
               s.branch.id,
               id,
               "collision",
               s.customer.id,
               first
             )

    assert {:ok, row} = BookingReservations.get(s.owner.id, s.org.id, s.branch.id, id)
    assert Repo.get!(Occupancy, row.occupancy_id).active

    assert {:ok, [visit]} =
             BookingReservations.convert(
               s.owner.id,
               s.org.id,
               s.branch.id,
               id,
               "assign",
               s.customer.id,
               later
             )

    assert {:ok, [^visit]} =
             BookingReservations.convert(
               s.owner.id,
               s.org.id,
               s.branch.id,
               id,
               "assign",
               s.customer.id,
               later
             )

    assert {:error, :not_found} = BookingReservations.get(s.owner.id, s.org.id, s.branch.id, id)
    assert Repo.get!(BookingReservations, id).converted_booking_id == visit
    assert Repo.get!(Booking, visit).customer_id == s.customer.id

    assert {:error, :not_found} =
             BookingReservations.cancel(s.owner.id, s.org.id, s.branch.id, id, "stale")
  end

  test "conflict in later slot rolls back earlier holds", %{
    s: s,
    first: first,
    later: later,
    parent: parent
  } do
    assert {:error, {:unavailable, [_]}} =
             BookingReservations.create(s.owner.id, s.org.id, "reserve", parent, [later, first])

    refute Repo.exists?(BookingReservations)
    assert {:ok, [_]} = Bookings.book(s.owner.id, s.org.id, "untouched", s.customer.id, [later])
  end
end

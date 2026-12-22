defmodule Ritmica.SpaceAvailabilityTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Bookings, Organizations, Spaces}
  alias Ritmica.Scheduling.Booking
  alias Ritmica.Spaces.Availability

  setup do
    s = studio()

    people =
      for n <- 1..4 do
        p = performer(s, "Coach #{n}")
        shift(s, p)
        p
      end

    %{s: s, people: people}
  end

  test "empty group reserves the whole room, including both buffers, and adjacent slots fit", %{
    s: s,
    people: [a, b | _]
  } do
    %{sessions: [date]} = series(s, a, [moment(s, ~T[10:00:00])], 4)
    assert date.space_id
    assert {:error, {:space, 0, conflict}} = update(s, %{id: date.space_id, archived: true})
    assert conflict.errors[:name]
    assert Ritmica.Repo.reload!(date).space_id == date.space_id
    assert {:error, {:space, reason}} = book(s, b, ~T[10:45:00], "inside")
    assert reason =~ "09:45"
    assert reason =~ "10:45"
    assert {:ok, [_]} = book(s, b, ~T[11:00:00], "adjacent")
    assert {:error, {:space, 0, changes}} = update(s, %{id: date.space_id, capacity: 3})
    assert elem(changes.errors[:name], 0) =~ "требуется 4"

    assert {:error, {:space, 0, _}} =
             update(s, %{
               id: date.space_id,
               closures: [%{starts_at: "#{s.day}T09:55", ends_at: "#{s.day}T10:05"}]
             })

    assert {:ok, [%{capacity: nil, closures: []}]} =
             Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)
  end

  test "an exclusive limit is checked against the session size independently of attendance",
       %{s: s, people: [a, b | _]} do
    {:ok, [room]} = Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)
    {:ok, _} = update(s, %{id: room.id, capacity: 10})
    %{sessions: [date]} = series(s, a, [moment(s, ~T[10:00:00])], 6)

    {:ok, [_]} =
      Bookings.book(s.owner.id, s.org.id, "participant", s.customer.id, [
        %{branch_id: s.branch.id, session_id: date.id}
      ])

    assert {:error, {:space, _}} = book(s, b, ~T[10:00:00], "parallel")

    row = %{
      branch_id: s.branch.id,
      service_id: s.service.id,
      starts_at: moment(s, ~T[11:00:00]),
      ends_at: moment(s, ~T[11:30:00]),
      capacity: 11
    }

    assert {:error, {:space, message}} = Availability.check(s.org.id, [row])
    assert message =~ "10 из 10, требуется 11"
    assert {:ok, [_]} = book(s, b, ~T[11:00:00], "adjacent")
  end

  test "participants inherit the date, two independent visits fill the remaining seats and cancellation releases one",
       %{s: s, people: [a, b, c, d]} do
    id = shared_space!(s, 6)
    %{sessions: [date]} = series(s, a, [moment(s, ~T[10:00:00])], 4)

    assert {:ok, [participant]} =
             Bookings.book(s.owner.id, s.org.id, "group", s.customer.id, [
               %{branch_id: s.branch.id, session_id: date.id}
             ])

    assert [%{space_id: nil, space: %{id: ^id}}] =
             Availability.decorate([Repo.get!(Booking, participant)])

    assert {:ok, [one]} = book(s, b, ~T[10:00:00], "one")
    assert {:ok, [_]} = book(s, c, ~T[10:00:00], "two")
    assert {:ok, _} = Bookings.cancel(s.owner.id, s.org.id, "remove", participant, "test")
    assert {:error, {:space, _}} = book(s, d, ~T[10:00:00], "three")
    assert {:error, {:space, 0, _}} = update(s, %{id: id, mode: :exclusive})
    assert {:ok, _} = Bookings.cancel(s.owner.id, s.org.id, "free", one, "test")
    assert {:ok, [_]} = book(s, d, ~T[10:00:00], "three")
  end

  test "peak is measured per segment, proposed dates share a single capacity budget", %{s: s} do
    id = shared_space!(s, 6)

    row = fn start, finish, n ->
      %{
        branch_id: s.branch.id,
        service_id: s.service.id,
        starts_at: moment(s, start),
        ends_at: moment(s, finish),
        capacity: n
      }
    end

    batch = [
      row.(~T[10:00:00], ~T[11:00:00], 4),
      row.(~T[11:00:00], ~T[12:00:00], 4),
      row.(~T[10:00:00], ~T[12:00:00], 2)
    ]

    assert {:ok, rows} = Availability.check(s.org.id, batch)
    assert Enum.all?(rows, &(&1.space_id == id))
    assert {:error, {:space, _}} = Availability.check(s.org.id, batch ++ [hd(batch)])

    assert {:error, {:space, _}} =
             Availability.check(s.org.id, [Map.put(hd(batch), :space_id, -1)])

    assert {:ok, _} =
             update(s, %{
               id: id,
               closures: [%{starts_at: "#{s.day}T10:45", ends_at: "#{s.day}T11:00"}]
             })

    assert {:error, {:space, msg}} = Availability.check(s.org.id, batch)
    assert msg =~ "закрыт"
    assert {:ok, [_]} = Availability.check(s.org.id, [Enum.at(batch, 1)])
  end

  defp book(s, p, time, key),
    do:
      Bookings.book(s.owner.id, s.org.id, key, s.customer.id, [selection(s, moment(s, time), p)])

  defp update(s, attrs),
    do: Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{spaces: [attrs]})
end

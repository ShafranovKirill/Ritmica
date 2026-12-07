defmodule Ritmica.JournalWorkingHoursTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Bookings, Scheduling}
  alias Ritmica.Scheduling.Journal

  test "bookings and their buffers occupy working hours while breaks and days off have no working interval" do
    s = studio("journal-working-hours")
    trainer = performer(s)
    off = performer(s, "Off duty")
    shift(s, trainer)

    rule(s, trainer, %{kind: :break, day: s.day, starts_at: ~T[13:00:00], ends_at: ~T[14:00:00]})
    rule(s, trainer, %{kind: :break, day: s.day, starts_at: ~T[07:30:00], ends_at: ~T[08:15:00]})
    rule(s, off, %{kind: :break, day: s.day, starts_at: ~T[13:00:00], ends_at: ~T[14:00:00]})

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "working-hours", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    assert {:ok, %{people: people, windows: free, working_windows: working, breaks: breaks}} =
             Journal.free_windows(s.owner.id, s.org.id, s.branch.id, s.day, 7, %{})

    assert MapSet.new(people, & &1.id) == MapSet.new([trainer.id, off.id])

    interval = fn from, to ->
      %{performer_id: trainer.id, from: moment(s, from), to: moment(s, to)}
    end

    assert working == [
             interval.(~T[08:15:00], ~T[13:00:00]),
             interval.(~T[14:00:00], ~T[20:00:00])
           ]

    assert free == [
             interval.(~T[08:15:00], ~T[09:45:00]),
             interval.(~T[10:45:00], ~T[13:00:00]),
             interval.(~T[14:00:00], ~T[20:00:00])
           ]

    assert breaks == [
             interval.(~T[08:00:00], ~T[08:15:00]),
             interval.(~T[13:00:00], ~T[14:00:00])
           ]
  end

  test "cancelling the visible part of a recurring overnight break skips only that occurrence" do
    s = studio("skip-overnight-break")
    trainer = performer(s)
    next_day = Date.add(s.day, 1)

    shift(s, trainer, %{starts_at: ~T[22:00:00], ends_at: ~T[03:00:00]})

    rule(s, trainer, %{
      kind: :break,
      weekday: Date.day_of_week(s.day),
      starts_at: ~T[23:30:00],
      ends_at: ~T[00:30:00]
    })

    rule(s, trainer, %{
      kind: :break,
      day: next_day,
      starts_at: ~T[01:00:00],
      ends_at: ~T[01:15:00]
    })

    breaks_on = fn date ->
      {:ok, %{breaks: breaks}} =
        Journal.free_windows(s.owner.id, s.org.id, s.branch.id, date, 1, %{})

      Enum.map(breaks, &{&1.from, &1.to})
    end

    assert [{from, to}, other_break] = breaks_on.(next_day)
    assert from == moment(s, ~T[00:00:00], next_day)
    assert to == moment(s, ~T[00:30:00], next_day)
    interval = {DateTime.to_unix(from, :microsecond), DateTime.to_unix(to, :microsecond)}

    assert {:ok, :saved} =
             Scheduling.cancel_break(
               s.owner.id,
               s.org.id,
               s.branch.id,
               trainer.id,
               next_day,
               interval
             )

    assert breaks_on.(s.day) == []
    assert breaks_on.(next_day) == [other_break]
    assert [{next_from, next_to}] = breaks_on.(Date.add(next_day, 7))
    assert next_from == DateTime.add(from, 7, :day)
    assert next_to == DateTime.add(to, 7, :day)
  end
end

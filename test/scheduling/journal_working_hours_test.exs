defmodule Ritmica.JournalWorkingHoursTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures

  alias Ritmica.Bookings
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
end

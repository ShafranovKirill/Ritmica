defmodule Ritmica.AvailabilityTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Bookings, Catalog, Organizations, Scheduling}
  alias Ritmica.Scheduling.{Calendar, Projection}

  test "buffer fits the shift boundary and does not overlap a break" do
    s = studio()
    trainer = performer(s)
    shift(s, trainer, %{starts_at: ~T[09:00:00], ends_at: ~T[12:00:00]})
    rule(s, trainer, %{day: s.day, kind: :break, starts_at: ~T[10:15:00], ends_at: ~T[10:30:00]})

    assert times(s, s.day) == [
             ~T[09:15:00],
             ~T[09:30:00],
             ~T[10:45:00],
             ~T[11:00:00],
             ~T[11:15:00]
           ]
  end

  test "a shift crosses midnight and a dated closure blocks the carry to the next day" do
    s = studio()
    trainer = performer(s)
    shift(s, trainer, %{starts_at: ~T[22:00:00], ends_at: ~T[02:00:00]})
    next = Date.add(s.day, 1)

    assert ~T[23:45:00] in times(s, s.day)

    assert times(s, next) == [
             ~T[00:00:00],
             ~T[00:15:00],
             ~T[00:30:00],
             ~T[00:45:00],
             ~T[01:00:00],
             ~T[01:15:00]
           ]

    rule(s, trainer, %{day: next, kind: :closed})
    refute ~T[23:45:00] in times(s, s.day)
    assert times(s, next) == []
  end

  test "dated shift replaces the weekly shift, and step, horizon and notice limit starts" do
    s = studio()
    trainer = performer(s)
    shift(s, trainer)
    rule(s, trainer, %{kind: :shift, day: s.day, starts_at: ~T[10:00:00], ends_at: ~T[12:00:00]})

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               booking_step_minutes: 30
             })

    assert times(s, s.day) == [~T[10:30:00], ~T[11:00:00]]

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               booking_notice_minutes: 8 * 1440
             })

    assert times(s, s.day) == []

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               booking_notice_minutes: 0,
               booking_horizon_days: 6
             })

    assert times(s, s.day) == []
  end

  test "any performer considers eligible offerings and public visibility" do
    s = studio()
    trainer = performer(s)
    private = performer(s, "Private")
    offer(s, private, s.branch, %{price_minor: 0, public: false})
    {:ok, unqualified} = Catalog.create_performer(s.owner.id, s.org.id, %{name: "Unqualified"})
    {:ok, _} = Catalog.assign_performer(s.owner.id, s.org.id, s.branch.id, unqualified.id)
    for p <- [trainer, private, unqualified], do: shift(s, p)
    public!(s)

    assert {:ok, %{slots: [_ | _] = slots}} =
             Scheduling.public_availability(s.org.slug, s.branch.id, s.service.id, s.day)

    assert Enum.uniq(Enum.map(slots, & &1.performer_id)) == [trainer.id]

    assert {:ok, %{slots: []}} =
             Scheduling.public_availability(
               s.org.slug,
               s.branch.id,
               s.service.id,
               s.day,
               private.id
             )

    assert {:ok, %{slots: staff_slots}} =
             Scheduling.availability(s.owner.id, s.org.id, s.branch.id, s.service.id, s.day)

    assert MapSet.new(staff_slots, & &1.performer_id) == MapSet.new([trainer.id, private.id])

    request = selection(s, moment(s, ~T[10:00:00]))

    assert {:ok, [id]} =
             Bookings.public_book(
               s.org.slug,
               "select-any",
               %{name: "Guest", phone: "+79991234568"},
               [request]
             )

    assert Repo.get!(Ritmica.Scheduling.Booking, id).performer_id == trainer.id
  end

  test "stale projection falls back to source and an old worker cannot publish after a newer revision" do
    s = studio()
    trainer = performer(s)
    shift(s, trainer)
    assert times(s, s.day) != []
    old = Repo.get_by!(Projection, branch_id: s.branch.id, performer_id: trainer.id, day: s.day)
    assert :ok = perform(old)
    assert Repo.reload!(old).projected_revision == old.revision

    rule(s, trainer, %{kind: :closed, day: s.day})
    stale = Repo.reload!(old)
    assert stale.revision > stale.projected_revision
    assert times(s, s.day) == []
    assert :ok = perform(stale)
    assert :ok = Projection.publish(old.id, old.revision, [{1, 2}])
    assert :ok = perform(old)
    assert %{intervals: [], projected_revision: rev} = Repo.reload!(old)
    assert rev == stale.revision
  end

  test "DST gaps are skipped and both instants of an ambiguous local slot can be represented" do
    branch = %{time_zone: "Europe/Berlin"}
    assert [] == Calendar.local_times(~D[2027-03-28], ~T[02:30:00], branch)
    assert [earlier, later] = Calendar.local_times(~D[2027-10-31], ~T[02:30:00], branch)
    assert DateTime.diff(later, earlier, :minute) == 60
  end

  defp perform(row),
    do: Projection.perform(%Oban.Job{args: %{"id" => row.id, "revision" => row.revision}})

  defp times(studio, day) do
    assert {:ok, %{slots: slots}} =
             Scheduling.availability(
               studio.owner.id,
               studio.org.id,
               studio.branch.id,
               studio.service.id,
               day
             )

    Enum.map(slots, fn slot ->
      slot.starts_at
      |> DateTime.shift_zone!(studio.branch.time_zone)
      |> DateTime.to_time()
      |> Time.truncate(:second)
    end)
  end
end

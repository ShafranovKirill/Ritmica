defmodule Ritmica.AvailabilityTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Bookings, Catalog, Organizations, Scheduling}
  alias Ritmica.Scheduling.{Calendar, Projection}

  test "read projections match the source columns, including enum mappings" do
    alias Ritmica.ReservationFacts
    alias Ritmica.Scheduling.Directory

    for {projection, source} <- [
          {Directory.Space, Ritmica.Spaces.Space},
          {Directory.Category, Catalog.Category},
          {Directory.Service, Catalog.Service},
          {Directory.Performer, Catalog.Performer},
          {ReservationFacts.Booking, Scheduling.Booking},
          {ReservationFacts.Session, Scheduling.Session},
          {ReservationFacts.BookingReservations, Scheduling.BookingReservations},
          {ReservationFacts.Occupancy, Scheduling.Occupancy}
        ] do
      assert projection.__schema__(:source) == source.__schema__(:source)

      for field <- projection.__schema__(:fields) do
        assert projection.__schema__(:type, field) == source.__schema__(:type, field)

        assert projection.__schema__(:field_source, field) ==
                 source.__schema__(:field_source, field)
      end
    end
  end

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

  test "dated online hours govern public starts and leave the staff grid available" do
    s = studio("dated-online-hours")
    trainer = performer(s)
    shift(s, trainer)
    public!(s)

    assert {:ok, %{from_minute: 600, to_minute: 660}} =
             Scheduling.set_online_hours(
               s.owner.id,
               s.org.id,
               s.branch.id,
               trainer.id,
               s.day,
               [605],
               {600, 660}
             )

    assert {:ok, %{slots: [%{starts_at: start}]}} =
             Scheduling.public_availability(s.org.slug, s.branch.id, s.service.id, s.day)

    assert start == moment(s, ~T[10:05:00])
    assert ~T[10:00:00] in times(s, s.day)

    guest = %{name: "Guest", phone: "+79995551234"}
    off = selection(s, moment(s, ~T[10:00:00]), trainer)

    assert {:error, {:unavailable, [_]}} =
             Bookings.public_book(s.org.slug, "online-outside", guest, [off])

    assert {:ok, [_]} =
             Bookings.public_book(s.org.slug, "online-inside", guest, [
               selection(s, start, trainer)
             ])
  end

  test "editing a dated shift is atomic and cancelling it requires moving existing visits" do
    s = studio("change-dated-hours")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, :saved} =
             Scheduling.change_workdays(
               s.owner.id,
               s.org.id,
               s.branch.id,
               trainer.id,
               :edit,
               [s.day],
               [{~T[09:00:00], ~T[17:00:00]}],
               [{~T[12:00:00], ~T[13:00:00]}]
             )

    refute ~T[12:00:00] in times(s, s.day)
    assert ~T[12:00:00] in times(s, Date.add(s.day, 7))

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "busy", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    assert {:error, :workday_conflict} =
             Scheduling.change_workdays(
               s.owner.id,
               s.org.id,
               s.branch.id,
               trainer.id,
               :remove,
               [Date.add(s.day, 7), s.day],
               [],
               []
             )

    assert ~T[12:00:00] in times(s, Date.add(s.day, 7))

    assert {:ok, :saved} =
             Scheduling.change_workdays(
               s.owner.id,
               s.org.id,
               s.branch.id,
               trainer.id,
               :remove,
               [Date.add(s.day, 7)],
               [],
               []
             )

    assert times(s, Date.add(s.day, 7)) == []
  end

  test "first calendar read after a zone change uses the new local shift without waiting for a worker" do
    s = studio("move-zone")
    p = performer(s)
    shift(s, p)
    original = times(s, s.day)
    assert [~T[08:15:00] | _] = original
    old = Repo.get_by!(Projection, branch_id: s.branch.id, performer_id: p.id, day: s.day)
    assert :ok = perform(old)

    assert {:ok, branch} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               time_zone: "Asia/Yekaterinburg"
             })

    refute branch.time_zone == s.branch.time_zone
    assert Repo.reload!(old).revision > old.revision
    assert times(%{s | branch: branch}, s.day) == original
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
    do:
      Projection.perform(%Oban.Job{
        args: %{
          "version" => 1,
          "organization_id" => row.organization_id,
          "id" => row.id,
          "revision" => row.revision
        }
      })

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

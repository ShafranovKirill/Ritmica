defmodule Ritmica.Scheduling.MasterProTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Bookings, Catalog, Organizations, Scheduling}
  alias Ritmica.Scheduling.{BookingWeek, Calendar, GroupScheduleCopy, Windows}

  defp managed(mode, duration) do
    s = if mode == :master, do: provisioned_studio("master-availability", :master), else: studio()
    p = performer(s)
    public!(s)

    {:ok, _} =
      Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
        duration_minutes: duration,
        buffer_before_minutes: 0,
        buffer_after_minutes: 0,
        booking_policy: %{"booking_step_minutes" => 30}
      })

    profile = Repo.get!(Organizations.OwnerSetup, s.org.id)

    Repo.update!(
      Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete)
    )

    {s, p}
  end

  defp assert_times(s, p, times) do
    expected = Enum.map(times, &moment(s, &1))

    {:ok, %{slots: public}} =
      Scheduling.public_availability(s.org.slug, s.branch.id, s.service.id, s.day)

    {:ok, %{slots: staff}} =
      Scheduling.availability(s.owner.id, s.org.id, s.branch.id, s.service.id, s.day)

    {:ok, journal} =
      Windows.slots(
        s.owner.id,
        s.org.id,
        s.branch.id,
        s.service.id,
        [p.id],
        Date.range(s.day, s.day),
        nil
      )

    {:ok, week} =
      Ritmica.OrganizationStorage.run(s.org.id, fn ->
        BookingWeek.read(s.org.id, s.branch.id, s.service.id, p.id, s.day, s.day, nil)
      end)

    for slots <- [staff, public, journal, week.times],
        do: assert(Enum.map(slots, & &1.starts_at) == expected)
  end

  test "location rules stay local and the service can override its start step" do
    s = studio("rules-two")
    public!(s)
    other = Ritmica.TestFixtures.add_branch(s, "Park")

    for branch <- [s.branch, other] do
      trainer = performer(s, branch.name, branch)
      shift(s, trainer, %{}, branch)
    end

    starts = fn branch ->
      {:ok, %{slots: slots}} =
        Scheduling.public_availability(s.org.slug, branch.id, s.service.id, s.day)

      Enum.map(slots, & &1.starts_at)
    end

    first = starts.(s.branch)
    assert length(first) > 2

    update = fn attrs ->
      {:ok, _} = Organizations.update_branch(s.owner.id, s.org.id, other.id, attrs)
    end

    update.(%{booking_step_minutes: 60, booking_horizon_days: 0, booking_notice_minutes: 60})
    assert starts.(other) == []
    assert starts.(s.branch) == first
    update.(%{booking_horizon_days: 7})
    [a, b | _] = starts.(other)
    assert DateTime.diff(b, a) == 3600
    assert starts.(s.branch) == first

    {:ok, _} =
      Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
        booking_policy: %{"booking_step_minutes" => 30}
      })

    [a, b | _] = starts.(other)
    assert DateTime.diff(b, a) == 1800
  end

  for mode <- [:master, :pro] do
    @mode mode
    test "#{@mode} day gives seven, then four starts and restores them on cancellation" do
      {s, p} = managed(@mode, 60)
      a = s.owner.id
      o = s.org.id
      b = s.branch.id
      work = %{day: s.day, weekday: nil, starts_at: ~T[10:00:00], ends_at: ~T[14:00:00]}

      if @mode == :master do
        rows = [row(s, p, work.starts_at, work.ends_at)]
        {:ok, plan} = Windows.preview(a, o, b, rows)
        {:ok, [_]} = Windows.apply(a, o, b, rows, plan, "open")
      else
        shift(s, p, work)
      end

      assert {:ok, %{closed: true, slots: []}} =
               Scheduling.form_day(
                 o,
                 b,
                 s.service.id,
                 {:starts, Date.add(s.day, -1)},
                 p.id,
                 :classic,
                 nil,
                 :preview
               )

      assert {:ok, %{closed: false, slots: [_ | _], last_date: %Date{}}} =
               Scheduling.form_day(
                 o,
                 b,
                 s.service.id,
                 {:starts, s.day},
                 p.id,
                 :classic,
                 nil,
                 :preview
               )

      times = Enum.map(0..6, &Time.add(~T[10:00:00], &1 * 30, :minute))
      assert_times(s, p, times)
      # Managed schedules still use primary facts even if a legacy projection is warm.
      {:ok, _} =
        Ritmica.OrganizationStorage.run(o, fn ->
          row = %Scheduling.Projection{
            organization_id: o,
            branch_id: b,
            performer_id: p.id,
            day: s.day,
            revision: 1,
            projected_revision: 1,
            intervals: []
          }

          {:ok, Repo.insert!(row, on_conflict: :nothing)}
        end)

      assert_times(s, p, times)
      start = moment(s, ~T[10:30:00])
      {:ok, [id]} = Bookings.book(a, o, "first", s.customer.id, [selection(s, start, p)])
      assert_times(s, p, Enum.drop(times, 3))
      assert {:ok, :busy} = Windows.explain(a, o, b, p.id, s.service.id, start, nil)
      {:ok, _} = Bookings.cancel(a, o, "cancel", id, "По запросу")
      assert_times(s, p, times)

      if @mode == :pro do
        other = performer(s, "Second")
        shift(s, other, work)
        {:ok, [_]} = Bookings.book(a, o, "again", s.customer.id, [selection(s, start, p)])

        {:ok, %{slots: slots}} =
          Scheduling.public_availability(s.org.slug, b, s.service.id, s.day)

        assert length(slots) == 11
        assert length(Enum.uniq_by(slots, & &1.starts_at)) == 7
        assert Enum.count(slots, &(&1.performer_id == other.id)) == 7
      end
    end
  end

  test "a 45 minute shift explains the missing 15 minutes separately from a closure" do
    {s, p} = managed(:pro, 60)
    shift(s, p, %{day: s.day, weekday: nil, starts_at: ~T[10:00:00], ends_at: ~T[10:45:00]})

    check = fn time ->
      Windows.explain(s.owner.id, s.org.id, s.branch.id, p.id, s.service.id, moment(s, time), nil)
    end

    assert {:ok, {:short, 15}} = check.(~T[10:00:00])
    assert {:ok, :closed} = check.(~T[11:00:00])
  end

  test "Pro intersects dated shifts, branch hours and break; a booking removes every overlapping start" do
    {s, p} = managed(:pro, 60)
    assert_times(s, p, [])
    shift(s, p)
    rule(s, p, %{day: s.day, kind: :shift, starts_at: ~T[08:00:00], ends_at: ~T[14:00:00]})
    rule(s, p, %{day: s.day, kind: :break, starts_at: ~T[12:00:00], ends_at: ~T[12:30:00]})

    {:ok, _} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        address: "Тестовая 1",
        opening_hours: %{
          "days" => Enum.map(1..7, &to_string/1),
          "from" => "10:00",
          "to" => "22:00"
        }
      })

    assert_times(
      s,
      p,
      Enum.map(~w(10:00:00 10:30:00 11:00:00 12:30:00 13:00:00), &Time.from_iso8601!/1)
    )

    req = selection(s, moment(s, ~T[10:30:00]), p)
    {:ok, [id]} = Bookings.book(s.owner.id, s.org.id, "visit", s.customer.id, [req])
    assert_times(s, p, Enum.map(~w(12:30:00 13:00:00), &Time.from_iso8601!/1))
    assert {:ok, [^id]} = Bookings.book(s.owner.id, s.org.id, "visit", s.customer.id, [req])

    {:ok, [card]} =
      Scheduling.Journal.list(s.owner.id, s.org.id, s.branch.id, s.day, :day, %{
        category_id: s.service.category_id
      })

    assert card.booking.id == id

    assert {:ok, []} =
             Scheduling.Journal.list(s.owner.id, s.org.id, s.branch.id, s.day, :day, %{
               category_id: -1
             })

    assert {:error, :mode_restricted} =
             Windows.preview(s.owner.id, s.org.id, s.branch.id, [
               row(s, p, ~T[17:00:00], ~T[20:00:00])
             ])

    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])

    assert {:ok, %{scheduled_minutes: 210, occupied_minutes: 60}} =
             Ritmica.Reports.branch(s.owner.id, s.org.id, s.branch.id, s.day, s.day)

    assert {:ok, %{totals: [%{value: 3600.0, denominator: 12600.0}]}} =
             Ritmica.Reports.CardQuery.read(s.owner.id, s.org.id, 7, s.day, s.day)
  end

  test "Pro dated shift supersedes the previous weekly shift carrying into the local date" do
    {s, p} = managed(:pro, 60)
    previous = Date.add(s.day, -1)

    shift(s, p, %{
      weekday: Date.day_of_week(previous),
      starts_at: ~T[22:00:00],
      ends_at: ~T[12:00:00]
    })

    rule(s, p, %{day: s.day, kind: :shift, starts_at: ~T[17:00:00], ends_at: ~T[18:00:00]})
    assert_times(s, p, [~T[17:00:00]])
  end

  test "Master ignores personal shifts and merges compatible manual intervals without duplicate starts" do
    {s, p} = managed(:master, 90)
    rows = [row(s, p, ~T[17:00:00], ~T[19:00:00]), row(s, p, ~T[18:00:00], ~T[20:00:00])]
    assert {:ok, plan} = Windows.preview(s.owner.id, s.org.id, s.branch.id, rows)
    assert {:ok, [_, _]} = Windows.apply(s.owner.id, s.org.id, s.branch.id, rows, plan, "open")
    expected = Enum.map(~w(17:00:00 17:30:00 18:00:00 18:30:00), &Time.from_iso8601!/1)
    assert_times(s, p, expected)
    shift(s, p)
    assert_times(s, p, expected)
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])

    assert {:ok, %{scheduled_minutes: 180, occupied_minutes: 0}} =
             Ritmica.Reports.branch(s.owner.id, s.org.id, s.branch.id, s.day, s.day)

    req = selection(s, moment(s, ~T[10:00:00]), p)

    assert {:error, {:unavailable, [_]}} =
             Bookings.book(s.owner.id, s.org.id, "outside", s.customer.id, [req])
  end

  test "copying a group timetable creates empty sessions on matching dates and replays once" do
    {s, p} = managed(:pro, 60)

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes, :online_booking])

    Repo.update!(Ecto.Changeset.change(s.service, service_type: "group", capacity: 3))
    shift(s, p)
    %{sessions: [original]} = series(s, p, [moment(s, ~T[12:00:00])])

    {:ok, [booking]} =
      Bookings.book(s.owner.id, s.org.id, "original", s.customer.id, [
        %{branch_id: s.branch.id, session_id: original.id}
      ])

    row = %{performer_id: p.id, service_id: s.service.id, time: ~T[12:00:00], capacity: 2}
    rows = GroupScheduleCopy.copy_day([row, %{row | time: ~T[14:00:00]}])
    range = Date.range(Date.add(s.day, 1), Date.add(s.day, 14))
    args = [s.owner.id, s.org.id, s.branch.id, rows, range, [Date.day_of_week(s.day)]]

    assert {:ok, %{creations: 4, conflicts: [], revision: revision}} =
             apply(GroupScheduleCopy, :preview, args)

    assert {:ok, ids} = apply(GroupScheduleCopy, :confirm, args ++ [revision, "copy"])
    assert length(ids) == 4
    assert {:ok, ^ids} = apply(GroupScheduleCopy, :confirm, args ++ [revision, "copy"])
    assert %{session_id: id, status: :confirmed} = Repo.get!(Scheduling.Booking, booking)
    assert id == original.id
    assert Repo.aggregate(Scheduling.Booking, :count) == 1

    first_copy = Repo.get!(Scheduling.Session, hd(ids))

    {:ok, [participant]} =
      Bookings.book(s.owner.id, s.org.id, "new-participant", s.customer.id, [
        %{branch_id: s.branch.id, session_id: first_copy.id}
      ])

    assert {:error, {:review, %{affected_bookings: [^participant], creations: 0}}} =
             apply(GroupScheduleCopy, :confirm, args ++ [revision, "stale"])

    assert Repo.aggregate(Scheduling.Session, :count) == 5
  end

  test "notice includes the boundary instant only" do
    {s, p} = managed(:pro, 60)
    shift(s, p)
    branch = %{s.branch | booking_notice_minutes: 120}
    start = moment(s, ~T[18:00:00])
    now = DateTime.add(start, -120, :minute)
    assert Calendar.in_booking_window?(start, branch, now)
    refute Calendar.in_booking_window?(start, branch, DateTime.add(now, 1, :second))
    {:ok, member} = Ritmica.Access.authorize(s.owner.id, s.org.id, :schedule)
    req = selection(s, start, p)
    context = %{now: DateTime.add(now, 1, :second), performers: %{req => [p.id]}}
    branch = %{branch | schedule_mode: :pro}

    assert {:error, :unavailable} =
             Scheduling.BookingAllocation.reserve_series_slot(member, branch, req, context)

    assert {:ok, %{starts_at: ^start}} =
             Scheduling.BookingAllocation.reserve_series_slot(member, branch, req, %{
               context
               | now: now
             })
  end

  defp row(s, p, left, right),
    do: %{
      kind: :open,
      service_ids: [s.service.id],
      performer_id: p.id,
      starts_at: moment(s, left),
      ends_at: moment(s, right)
    }
end

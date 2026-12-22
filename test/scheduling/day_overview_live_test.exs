defmodule Ritmica.DayOverviewLiveTest do
  use Ritmica.DataCase, async: false

  import Ecto.Changeset, only: [change: 2]
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures

  alias Ritmica.{Notifications, Organizations, Waitlist}
  alias Ritmica.Scheduling.Calendar
  alias RitmicaWeb.{DayOverviewNavigation, GroupNavigation, JournalPaths, OperationsNavigation}

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "a desk administrator returns from the session card to the day overview and fills the last seat" do
    s = today_studio("overview-group")
    trainer = performer(s, "Тренер группы")
    shift(s, trainer)
    shift(s, trainer, %{weekday: Date.day_of_week(Date.add(s.day, 1))})
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])
    {:ok, _} = Notifications.configure(s.owner.id, s.org.id, :confirmed, :sms, true)

    %{sessions: [session, cancelled, tomorrow]} =
      series(
        s,
        trainer,
        [
          moment(s, ~T[14:00:00]),
          moment(s, ~T[16:00:00]),
          moment(s, ~T[14:00:00], Date.add(s.day, 1))
        ],
        1
      )

    {:ok, [room]} = Ritmica.Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)
    Repo.update!(change(session, space_id: room.id))
    Repo.update!(change(cancelled, cancelled_at: DateTime.utc_now()))

    desk = account("Администратор занятий")
    grant(s.owner, s.org, desk, :admin, [s.branch])
    conn = staff_conn(desk, "overview-group@example.test")
    path = DayOverviewNavigation.path(s.org.id, s.branch.id)
    journal = JournalPaths.journal_path(s.org.id, s.branch.id, %{})
    assert {:ok, initial, _} = live(conn, journal)
    assert has_element?(initial, ~s(a[aria-label="Расписание"][aria-current="page"]))
    analytics = ~s(#work-sidebar-nav .work-nav-disclosure[aria-label="Аналитика"])
    overview = analytics <> ~s( .work-nav-children > a:first-child[href="#{path}"])
    assert has_element?(initial, analytics <> " .work-nav-children > a:only-child", "Обзор дня")

    assert {:ok, view, _} =
             initial
             |> element(overview)
             |> render_click()
             |> follow_redirect(conn, path)

    assert has_element?(view, overview <> ~s([aria-current="page"]), "Обзор дня")
    assert has_element?(view, analytics <> " details[open]")
    assert has_element?(view, "header time[datetime='#{s.day}']")
    assert has_element?(view, "#day-upcoming tr", "Reformer")
    assert has_element?(view, "#day-upcoming tr .work-row-service", room.name)
    refute has_element?(view, "#day-seats")

    for excluded <- [cancelled, tomorrow] do
      refute has_element?(view, "#day-upcoming a[href*='session=#{excluded.id}']")
    end

    refute has_element?(view, "#day-notifications")

    group =
      GroupNavigation.session_path(s.org.id, s.branch.id, session.id, %{
        "day" => s.day,
        "from" => "day-overview"
      })

    assert {:ok, upcoming, _} =
             view
             |> element("#day-upcoming a", "Reformer")
             |> render_click()
             |> follow_redirect(conn, group)

    assert {:ok, view, _} =
             upcoming
             |> element("[data-group-close]")
             |> render_click()
             |> follow_redirect(conn, path)

    assert {:ok, card, _} =
             view
             |> element("#day-upcoming a", "Reformer")
             |> render_click()
             |> follow_redirect(conn, group)

    assert has_element?(card, "#group-sheet #group-seat-count", "Занято 0 / 1")
    card |> element("#schedule-add-client", "Добавить клиента") |> render_click()
    render_submit(form(card, "#group-participant-search"), %{"q" => s.customer.name})
    card |> element("#group-customer-#{s.customer.id}") |> render_click()
    assert render_submit(form(card, "#group-participant-book")) =~ "Участник записан."

    assert {:ok, updated, _} =
             card
             |> element("[data-group-close]")
             |> render_click()
             |> follow_redirect(conn, path)

    assert has_element?(updated, "#day-upcoming tr", "Reformer")
    refute has_element?(updated, "#day-notifications")
    refute render(updated) =~ s.customer.phone
  end

  test "matching requests remain actionable when the branch has no upcoming classes" do
    s = today_studio("overview-waitlist")
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])
    trainer = performer(s, "Доступный тренер")
    off_duty = performer(s, "Без смены")
    shift(s, trainer)
    request = wait_entry(s, trainer, s.day)
    unavailable = wait_entry(s, off_duty, s.day)
    future = wait_entry(s, trainer, Date.add(s.day, 1))
    closed = wait_entry(s, trainer, s.day)
    {:ok, _} = Waitlist.close(s.owner.id, s.org.id, closed.id)
    second = add_branch(s)
    desk = account("Администратор очереди")
    grant(s.owner, s.org, desk, :admin, [s.branch])
    conn = staff_conn(desk, "overview-waitlist@example.test")
    path = DayOverviewNavigation.path(s.org.id, s.branch.id)
    assert {:ok, view, _} = live(conn, path)

    assert has_element?(view, "#day-upcoming")
    refute has_element?(view, "#day-upcoming tbody tr")
    refute has_element?(view, "#day-windows")

    for excluded <- [unavailable, future, closed] do
      refute has_element?(view, "#day-waitlist a[href*='entry=#{excluded.id}']")
    end

    target =
      OperationsNavigation.path(s.org.id, :waitlist, s.branch.id, %{
        "entry" => request.id,
        "day" => s.day
      })

    assert {:ok, picker, _} =
             view
             |> element("#day-waitlist tbody a", s.customer.name)
             |> render_click()
             |> follow_redirect(conn, target)

    assert has_element?(picker, "#wait-entry-picker h2", s.customer.name)
    assert has_element?(picker, "#find-entry-slots input[value='#{s.day}']")
    assert has_element?(picker, "#invite-sms label", trainer.name)
    assert Repo.aggregate(Waitlist.Invitation, :count) == 0

    second_path = DayOverviewNavigation.path(s.org.id, second.id)
    assert {:ok, denied, _} = live(conn, second_path)
    assert has_element?(denied, "main [role=alert]", "Обзор дня недоступен.")
    refute has_element?(denied, "#day-waitlist")
    foreign = studio("overview-foreign")

    assert {:ok, denied, _} =
             live(conn, DayOverviewNavigation.path(foreign.org.id, foreign.branch.id))

    refute has_element?(denied, "#day-waitlist")

    owner_conn = staff_conn(s.owner, "overview-switch@example.test")
    assert {:ok, owner, _} = live(owner_conn, path)
    journal_path = RitmicaWeb.JournalPaths.journal_path(s.org.id, second.id, %{})

    assert {:ok, journal, _} =
             owner
             |> element(~s(#work-branch-menu a[href="#{journal_path}"]))
             |> render_click()
             |> follow_redirect(owner_conn, journal_path)

    assert {:ok, switched, _} =
             journal
             |> element(~s(#work-sidebar-nav a[href="#{second_path}"]))
             |> render_click()
             |> follow_redirect(owner_conn, second_path)

    today = Calendar.local_date(DateTime.utc_now(), second)
    assert has_element?(switched, "header time[datetime='#{today}']")
    assert has_element?(switched, "#day-waitlist")
    refute has_element?(switched, "#day-waitlist tbody tr")
    refute has_element?(switched, "#day-windows")

    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [])
    assert {:ok, no_groups, _} = live(owner_conn, path)
    refute has_element?(no_groups, "#day-upcoming")
    refute has_element?(no_groups, "#day-seats")
    assert has_element?(no_groups, "#day-waitlist tr", s.customer.name)

    coach = account("Исполнитель")
    grant(s.owner, s.org, coach, :performer, [s.branch])
    coach_conn = staff_conn(coach, "overview-coach@example.test")

    assert {:ok, coach_journal, _} =
             live(coach_conn, JournalPaths.journal_path(s.org.id, s.branch.id, %{}))

    refute has_element?(coach_journal, ~s(#work-sidebar-nav a[href="#{path}"]))
    assert {:ok, restricted, _} = live(coach_conn, path)
    assert has_element?(restricted, "main [role=alert]", "Обзор дня недоступен.")
  end

  @tag capture_log: true
  test "a failed waitlist query can be retried while visits and classes stay visible" do
    s = today_studio("overview-retry")
    trainer = performer(s)
    shift(s, trainer)
    wait_entry(s, trainer, s.day)
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])
    desk = account("Администратор")
    grant(s.owner, s.org, desk, :admin, [s.branch])
    conn = staff_conn(desk, "overview-retry@example.test")

    Repo.query!("ALTER TABLE wait_entries RENAME TO wait_entries_test_unavailable")
    assert {:ok, view, _} = live(conn, DayOverviewNavigation.path(s.org.id, s.branch.id))
    assert has_element?(view, "#day-upcoming")
    refute has_element?(view, "#day-upcoming tbody tr")
    assert has_element?(view, "#day-visits")
    assert has_element?(view, "#day-waitlist [role=alert]", "Не удалось загрузить данные.")
    Repo.query!("ALTER TABLE wait_entries_test_unavailable RENAME TO wait_entries")

    view |> element("#day-waitlist button", "Повторить") |> render_click()
    assert has_element?(view, "#day-waitlist tr", s.customer.name)
    assert has_element?(view, "#day-visits")
    refute has_element?(view, "#day-waitlist [role=alert]")
  end

  test "the visit row links directly to the visit, customer, service and staff" do
    s = today_studio("overview-links")
    trainer = performer(s)
    shift(s, trainer)

    {:ok, [id]} =
      Ritmica.Bookings.book(s.owner.id, s.org.id, "visit-linked", s.customer.id, [
        selection(s, moment(s, ~T[14:00:00]), trainer)
      ])

    conn = staff_conn(s.owner, "overview-links@example.test")
    assert {:ok, view, _} = live(conn, DayOverviewNavigation.path(s.org.id, s.branch.id))
    assert has_element?(view, "#day-visits a", s.customer.name)
    assert has_element?(view, "#day-visits a", s.service.name)
    assert has_element?(view, "#day-visits a", trainer.name)
    visit = JournalPaths.visit_path(s.org.id, id, %{})

    assert {:ok, card, _} =
             view
             |> element(~s(#day-visits a[href="#{visit}"]))
             |> render_click()
             |> follow_redirect(conn, visit)

    assert has_element?(card, "#visit-sheet[data-visit-id='#{id}']")
  end

  test "individual day metrics and lists separate outstanding arrivals from future appointments" do
    s = studio("overview-individual")
    trainer = performer(s)
    shift(s, trainer)

    [pending, arrived, held, moved, upcoming, cancelled, missed, early] =
      for hour <- 9..16 do
        {:ok, [id]} =
          Ritmica.Bookings.book(s.owner.id, s.org.id, "visit-#{hour}", s.customer.id, [
            selection(s, moment(s, Time.new!(hour, 0, 0)), trainer)
          ])

        Repo.get!(Ritmica.Scheduling.Booking, id)
      end

    Repo.update!(change(arrived, attendance: :arrived))
    Repo.update!(change(held, payment_hold: true))
    {:ok, [room]} = Ritmica.Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)
    Repo.update!(change(upcoming, rescheduled_from_id: moved.id, space_id: room.id))
    Repo.update!(change(cancelled, status: :cancelled))
    Repo.update!(change(missed, status: :no_show))
    Repo.update!(change(early, attendance: :arrived))
    time = moment(s, ~T[12:15:00])

    assert {:ok, %{total: 5, arrived: 2, upcoming: 1, pending: 1}} =
             Ritmica.Scheduling.BranchDay.read(s.owner.id, s.org.id, s.branch.id, :metrics, time)

    assert {:ok, %{pending: [late], upcoming: [later]}} =
             Ritmica.Scheduling.BranchDay.read(s.owner.id, s.org.id, s.branch.id, :visits, time)

    assert {late.id, late.customer_id, late.performer_id} ==
             {pending.id, s.customer.id, trainer.id}

    assert later.id == upcoming.id
    assert later.room == room.name
  end

  test "the pending and upcoming visit lists each have their own preview limit" do
    s = studio("overview-preview")
    trainer = performer(s)
    shift(s, trainer, %{starts_at: ~T[05:00:00], ends_at: ~T[22:00:00]})

    ids =
      for hour <- 6..19 do
        {:ok, [id]} =
          Ritmica.Bookings.book(s.owner.id, s.org.id, "preview-#{hour}", s.customer.id, [
            selection(s, moment(s, Time.new!(hour, 0, 0)), trainer)
          ])

        id
      end

    now = moment(s, ~T[12:15:00])

    assert {:ok, %{pending: 7, upcoming: 7}} =
             Ritmica.Scheduling.BranchDay.read(s.owner.id, s.org.id, s.branch.id, :metrics, now)

    assert {:ok, %{pending: pending, upcoming: upcoming}} =
             Ritmica.Scheduling.BranchDay.read(s.owner.id, s.org.id, s.branch.id, :visits, now)

    assert Enum.map(pending, & &1.id) == Enum.slice(ids, 0, 6)
    assert Enum.map(upcoming, & &1.id) == Enum.slice(ids, 7, 6)
  end

  test "day boundary, changed zone and stale timer are scoped to the current screen" do
    s = today_studio("overview-clock")

    {:ok, v, _} =
      live(
        staff_conn(s.owner, "clock@example.test"),
        DayOverviewNavigation.path(s.org.id, s.branch.id)
      )

    a = :sys.get_state(v.pid).socket.assigns
    # Simulate the last rendered date immediately before local midnight.
    :sys.replace_state(v.pid, fn state ->
      put_in(state.socket.assigns.scope.day, Date.add(a.scope.day, -1))
    end)

    send(v.pid, {:timeout, a.tick, :refresh_day})
    render(v)
    current = :sys.get_state(v.pid).socket.assigns
    assert current.scope.day == s.day
    assert current.tick != a.tick

    {:ok, branch} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        time_zone: "Pacific/Kiritimati"
      })

    send(v.pid, {:timeout, current.tick, :refresh_day})
    render(v)
    latest = :sys.get_state(v.pid).socket.assigns
    assert latest.scope.branch.time_zone == branch.time_zone
    assert latest.scope.day == Calendar.local_date(DateTime.utc_now(), branch)
    send(v.pid, {:timeout, a.tick, :refresh_day})
    render(v)
    assert :sys.get_state(v.pid).socket.assigns.tick == latest.tick
  end

  test "a due visit refreshes both the preview and counters" do
    s = today_studio("overview-due")

    {:ok, v, _} =
      live(
        staff_conn(s.owner, "due@example.test"),
        DayOverviewNavigation.path(s.org.id, s.branch.id)
      )

    a = :sys.get_state(v.pid).socket.assigns

    :sys.replace_state(v.pid, fn state ->
      state
      |> put_in(
        [:socket, Access.key(:assigns), :blocks, :visits],
        {:ok, %{upcoming: [%{starts_at: DateTime.add(DateTime.utc_now(), -1)}], pending: []}}
      )
      |> put_in([:socket, Access.key(:assigns), :blocks, :metrics], :error)
    end)

    send(v.pid, {:timeout, a.tick, :refresh_day})
    render(v)
    blocks = :sys.get_state(v.pid).socket.assigns.blocks
    assert {:ok, %{upcoming: []}} = blocks.visits
    assert {:ok, %{total: 0}} = blocks.metrics
  end

  defp today_studio(slug) do
    s = studio(slug)
    now = DateTime.utc_now()
    offset = now.hour - 11
    zone = "Etc/GMT#{if offset >= 0, do: "+", else: "-"}#{abs(offset)}"

    {:ok, branch} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        time_zone: zone,
        booking_notice_minutes: 0
      })

    %{s | branch: branch, day: Calendar.local_date(now, branch)}
  end

  defp wait_entry(s, trainer, day) do
    {:ok, entry} =
      Waitlist.add(s.owner.id, s.org.id, %{
        customer_id: s.customer.id,
        branch_id: s.branch.id,
        service_id: s.service.id,
        performer_id: trainer.id,
        from_date: day,
        to_date: day
      })

    entry
  end
end

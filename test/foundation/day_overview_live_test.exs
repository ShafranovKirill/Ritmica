defmodule Ritmica.DayOverviewLiveTest do
  use Ritmica.DataCase, async: false

  import Ecto.Changeset, only: [change: 2]
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures

  alias Ritmica.{Notifications, Organizations, Waitlist}
  alias Ritmica.Scheduling.Calendar
  alias RitmicaWeb.{DayOverviewLive, GroupsLive, JournalPaths, OperationsLive}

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

    Repo.update!(change(cancelled, cancelled_at: DateTime.utc_now()))

    desk = account("Администратор занятий")
    grant(s.owner, s.org, desk, :admin, [s.branch])
    conn = staff_conn(desk, "overview-group@example.test")
    path = DayOverviewLive.path(s.org.id, s.branch.id)
    journal = JournalPaths.journal_path(s.org.id, s.branch.id, %{})
    assert {:ok, initial, _} = live(conn, journal)
    assert has_element?(initial, ~s(a[aria-label="Журнал"][aria-current="page"]))

    assert {:ok, view, _} =
             initial
             |> element(~s(a[aria-label="Обзор дня"]))
             |> render_click()
             |> follow_redirect(conn, path)

    assert has_element?(view, ~s(a[href="#{path}"][aria-current="page"]), "Обзор дня")
    assert has_element?(view, "header time[datetime='#{s.day}']")
    assert has_element?(view, "#day-upcoming li", "0 из 1 записано")
    assert has_element?(view, "#day-seats li", "Свободно 1")

    for excluded <- [cancelled, tomorrow] do
      refute has_element?(view, "#day-upcoming a[href*='session=#{excluded.id}']")
    end

    refute has_element?(view, "#day-notifications")

    group =
      GroupsLive.session_path(s.org.id, s.branch.id, session.id, %{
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
             |> element("#day-seats a", "Reformer")
             |> render_click()
             |> follow_redirect(conn, group)

    assert has_element?(card, "#group-sheet #group-seat-count", "Занято 0 / 1")
    render_submit(form(card, "#group-participant-search"), %{"q" => s.customer.name})
    card |> element("#group-customer-#{s.customer.id}") |> render_click()
    assert render_submit(form(card, "#group-participant-book")) =~ "Участник записан."

    assert {:ok, updated, _} =
             card
             |> element("[data-group-close]")
             |> render_click()
             |> follow_redirect(conn, path)

    assert has_element?(updated, "#day-upcoming li", "1 из 1 записано")
    assert has_element?(updated, "#day-seats p", "Сегодня свободных мест в группах нет.")

    {:ok, _} = Notifications.delegate(s.owner.id, s.org.id, desk.id, true)
    assert {:ok, updated, _} = live(conn, path)
    assert has_element?(updated, "#day-notifications li", "Подтверждение")
    refute render(updated) =~ s.customer.phone

    assert {:ok, registry, _} =
             updated
             |> element("#day-notifications li a")
             |> render_click()
             |> follow_redirect(conn)

    assert has_element?(registry, "h1", "Служебные уведомления")
    assert render(registry) =~ "Подтверждение"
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
    path = DayOverviewLive.path(s.org.id, s.branch.id)
    assert {:ok, view, _} = live(conn, path)

    assert has_element?(view, "#day-upcoming p", "Сегодня больше нет занятий.")
    assert has_element?(view, "#day-windows li", "Доступный тренер")

    for excluded <- [unavailable, future, closed] do
      refute has_element?(view, "#day-waitlist a[href*='entry=#{excluded.id}']")
    end

    target =
      OperationsLive.path(s.org.id, :waitlist, s.branch.id, %{
        "entry" => request.id,
        "day" => s.day
      })

    assert {:ok, picker, _} =
             view
             |> element("#day-waitlist li a", s.customer.name)
             |> render_click()
             |> follow_redirect(conn, target)

    assert has_element?(picker, "#wait-entry-picker h2", s.customer.name)
    assert has_element?(picker, "#find-entry-slots input[value='#{s.day}']")
    assert has_element?(picker, "#invite-sms label", trainer.name)
    assert Repo.aggregate(Waitlist.Invitation, :count) == 0

    windows =
      OperationsLive.path(s.org.id, :windows, s.branch.id, %{
        "day" => s.day,
        "service" => s.service.id,
        "performer" => trainer.id
      })

    assert {:ok, view, _} = live(conn, path)

    assert {:ok, search, _} =
             view
             |> element("#day-windows li a")
             |> render_click()
             |> follow_redirect(conn, windows)

    assert has_element?(search, "#window-selection")
    assert has_element?(search, "#window-filters input[value='#{s.day}']")

    second_path = DayOverviewLive.path(s.org.id, second.id)
    assert {:ok, denied, _} = live(conn, second_path)
    assert has_element?(denied, "main [role=alert]", "Обзор дня недоступен.")
    refute has_element?(denied, "#day-waitlist")
    foreign = studio("overview-foreign")
    assert {:ok, denied, _} = live(conn, DayOverviewLive.path(foreign.org.id, foreign.branch.id))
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
    assert has_element?(switched, "#day-waitlist p", "На сегодня нет подходящих окон для заявок.")

    assert has_element?(
             switched,
             "#day-windows p",
             "Сегодня свободных окон для индивидуальной записи нет."
           )

    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [])
    assert {:ok, no_groups, _} = live(owner_conn, path)
    refute has_element?(no_groups, "#day-upcoming")
    refute has_element?(no_groups, "#day-seats")
    assert has_element?(no_groups, "#day-waitlist li", s.customer.name)

    coach = account("Исполнитель")
    grant(s.owner, s.org, coach, :performer, [s.branch])
    coach_conn = staff_conn(coach, "overview-coach@example.test")

    assert {:ok, coach_journal, _} =
             live(coach_conn, JournalPaths.journal_path(s.org.id, s.branch.id, %{}))

    refute has_element?(coach_journal, ~s(a[aria-label="Обзор дня"]))
    assert {:ok, restricted, _} = live(coach_conn, path)
    assert has_element?(restricted, "main [role=alert]", "Обзор дня недоступен.")
  end

  @tag capture_log: true
  test "a failed waitlist query can be retried while windows and classes stay visible" do
    s = today_studio("overview-retry")
    trainer = performer(s)
    shift(s, trainer)
    wait_entry(s, trainer, s.day)
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])
    desk = account("Администратор")
    grant(s.owner, s.org, desk, :admin, [s.branch])
    conn = staff_conn(desk, "overview-retry@example.test")

    Repo.query!("ALTER TABLE wait_entries RENAME TO wait_entries_test_unavailable")
    assert {:ok, view, _} = live(conn, DayOverviewLive.path(s.org.id, s.branch.id))
    assert has_element?(view, "#day-upcoming p", "Сегодня больше нет занятий.")
    assert has_element?(view, "#day-windows li", trainer.name)
    assert has_element?(view, "#day-waitlist [role=alert]", "Не удалось загрузить данные.")
    Repo.query!("ALTER TABLE wait_entries_test_unavailable RENAME TO wait_entries")

    view |> element("#day-waitlist button", "Повторить") |> render_click()
    assert has_element?(view, "#day-waitlist li", s.customer.name)
    assert has_element?(view, "#day-windows li", trainer.name)
    refute has_element?(view, "#day-waitlist [role=alert]")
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

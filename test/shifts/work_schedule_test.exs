defmodule Ritmica.WorkScheduleTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures

  alias Ritmica.{
    Bookings,
    Catalog,
    Mail,
    Organizations,
    Payments,
    Scheduling,
    StaffPersonnel,
    Workplace
  }

  alias Ritmica.Scheduling.{Booking, BookingWeek, Groups, Session}
  alias Ritmica.Payments.{ShiftCancellation, ShiftItem}

  @endpoint RitmicaWeb.Endpoint

  setup do: Ritmica.WorkplaceFixtures.capture_workplace_mail()

  test "branch roster, shift intervals and buffered slots agree" do
    s = studio("roster-contract")

    ids =
      for name <- ["Anna", "Boris"] do
        p = performer(s, name)
        shift(s, p)
        p.id
      end

    a = s.owner.id
    o = s.org.id
    b = s.branch.id

    {{:ok, roster}, _, q1} =
      Ritmica.QueryProbe.capture(fn -> Catalog.branch_performers(a, o, b) end, self())

    {{:ok, {people, rules}}, _, q2} =
      Ritmica.QueryProbe.capture(fn -> Scheduling.work_schedule(a, o, b) end, self())

    {{:ok, %{slots: slots, sessions: []}}, _, q3} =
      Ritmica.QueryProbe.capture(
        fn -> Scheduling.availability(a, o, b, s.service.id, s.day) end,
        self()
      )

    assert length(q1) <= 9
    assert length(q2) <= 10
    assert length(q3) <= 18
    assert Enum.map(roster, & &1.id) == ids
    assert Enum.sort(Enum.map(people, & &1.id)) == ids

    for id <- ids do
      assert [%{kind: :shift, starts_at: ~T[08:00:00], ends_at: ~T[20:00:00]}] = rules[id]
    end

    first = moment(s, ~T[08:15:00])

    expected =
      for i <- 0..44, id <- ids do
        start = DateTime.add(first, i * 15, :minute)
        {id, start, DateTime.add(start, 30, :minute), 150_000}
      end

    assert Enum.map(slots, &{&1.performer_id, &1.starts_at, &1.ends_at, &1.price_minor}) ==
             expected
  end

  test "a shift submitted from an open editor is rejected after write access is revoked" do
    s = provisioned_studio("schedule-revoked")
    trainer = performer(s)
    original = shift(s, trainer)
    employee = account("Schedule manager")
    grant(s.owner, s.org, employee, :admin, [s.branch])

    {:ok, :admin} =
      Ritmica.Identity.update_role(
        s.org.created_by_id,
        s.org.id,
        :admin,
        %{"edit_schedule" => true},
        :any
      )

    path =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule?date=#{s.day}&view=week"

    {:ok, view, _} = live(staff_conn(employee), path)
    view |> element("#schedule-cell-#{trainer.id}-#{s.day}") |> render_click()
    assert has_element?(view, "#staff-schedule-dialog input[value='20:00']")

    # Exercise the submission before the tab receives the access-change notification.
    :sys.replace_state(view.pid, fn state ->
      Phoenix.PubSub.unsubscribe(Ritmica.PubSub, Workplace.access_topic(employee.id))
      state
    end)

    owner_conn =
      Ritmica.WorkplaceFixtures.operator_visit_conn(s, "schedule-revoking-operator@example.test")

    {:ok, roles, _} = live(owner_conn, "/panel/companies/#{s.org.id}/network/team/roles")
    roles |> element("#edit_role-admin") |> render_click()
    roles |> form("#editor-role-admin", %{"edit_schedule" => "false"}) |> render_submit()

    refute has_element?(roles, "#role-dialog")
    assert {:error, :forbidden} = Ritmica.Access.authorize(employee.id, s.org.id, :edit_schedule)

    view
    |> form("#staff-schedule-dialog form",
      shifts: %{"0" => %{"from" => "09:00", "to" => "14:00"}}
    )
    |> render_submit()

    assert has_element?(
             view,
             "#staff-schedule-dialog [role=alert]",
             "Не удалось сохранить. Проверьте права доступа."
           )

    assert Repo.reload!(original) == original

    assert {:ok, [^original]} =
             Ritmica.Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, trainer.id)
  end

  test "schedule reads rules only for selected people and never exposes contacts" do
    s = studio("filtered-people")
    one = performer(s, "Семён")
    two = performer(s, "Второй")
    shift(s, one)
    shift(s, two)

    read = fn search ->
      filters = %{staff: [], position: "", specialization: "", search: search}

      Ritmica.QueryProbe.capture(
        fn -> Scheduling.filtered_schedule(s.owner.id, s.org.id, s.branch.id, filters, true) end,
        self()
      )
    end

    {{:ok, {people, [row], rules}}, _, qs} = read.("семен")
    assert length(people) == 2
    assert row.id == one.id
    assert Map.keys(rules) == [one.id]
    assert Enum.all?(people, &is_nil(&1.account_id))
    assert Enum.any?(qs, &([one.id] in &1.params))
    {{:ok, {_, [], %{}}}, _, empty} = read.("missing")
    refute Enum.any?(empty, &String.contains?(&1.sql, "schedule_rules"))
  end

  test "monthly work schedule shows actual shifts and filters employees" do
    studio = studio("work-schedule-page")
    trainer = performer(studio, "График Тренер")
    other = performer(studio, "Второй Тренер")
    shift(studio, trainer)
    conn = staff_conn(studio.owner)
    month = Calendar.strftime(studio.day, "%Y-%m")
    base = "/panel/companies/#{studio.org.id}/locations/#{studio.branch.id}/work-schedule"

    assert {:ok, view, html} = live(conn, "#{base}?month=#{month}")
    assert html =~ "График работы"
    assert html =~ "08:00–20:00"
    assert has_element?(view, "table tbody th a", trainer.name)
    assert has_element?(view, "table tbody th a", other.name)

    assert {:ok, filtered, _} =
             live(conn, "#{base}?month=#{month}&staff=#{trainer.id}&schedule=yes")

    assert has_element?(filtered, "table tbody th a", trainer.name)
    refute has_element?(filtered, "table tbody th a", other.name)
    assert render_click(element(filtered, "a[aria-label='Следующий месяц']")) =~ trainer.name
    assert assert_patch(filtered) =~ "staff=#{trainer.id}"

    assert {:ok, week, _} = live(conn, "#{base}?view=week&date=#{studio.day}&staff=#{trainer.id}")
    assert has_element?(week, "table thead th", "Всего")
    assert render_click(element(week, "a[aria-label='Следующая неделя']")) =~ "График Тренер"
    next_week = assert_patch(week)
    assert next_week =~ "staff=#{trainer.id}"
    assert next_week =~ "date=#{Date.add(studio.day, 7)}"
    assert render_click(element(week, "a", "Месяц")) =~ trainer.name
    assert assert_patch(week) =~ "month=#{Date.add(studio.day, 7) |> Calendar.strftime("%Y-%m")}"
  end

  test "the master schedule retains its filter panel and period controls" do
    s = studio("master-schedule-filters", :master)
    trainer = performer(s)
    shift(s, trainer)

    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule?date=#{s.day}"
    {:ok, view, _} = live(staff_conn(s.owner), path)

    assert has_element?(view, "#schedule-period a[aria-label='Следующий месяц']")

    assert has_element?(
             view,
             "#schedule-filter-toggle[aria-label='Фильтры'] use[href='#ritmica-icon-settings-2']"
           )

    assert has_element?(view, "#schedule-filter-panel #schedule-staff-trigger")
    assert has_element?(view, "#schedule-filter-panel #schedule-filter-position button")
    refute has_element?(view, "#schedule-search")
    refute has_element?(view, ".schedule-mode")
  end

  test "plan marks weekly shifts, date overrides and days off and filters visible people" do
    s = studio("work-schedule-plan")
    employee = performer(s, "Анна Орлова")
    other = performer(s, "Иван Крылов")
    shift(s, employee)

    next = Date.add(s.day, 1)
    closed = Date.add(s.day, 2)

    rule(s, employee, %{kind: :shift, day: next, starts_at: ~T[10:00:00], ends_at: ~T[14:00:00]})
    rule(s, employee, %{kind: :closed, day: closed})

    base = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule"

    conn = staff_conn(s.owner)
    {:ok, view, _} = live(conn, "#{base}?month=#{Calendar.strftime(s.day, "%Y-%m")}")

    assert has_element?(view, "[data-plan=weekly] #schedule-cell-#{employee.id}-#{s.day}")

    assert has_element?(
             view,
             ".schedule-controls-plan #schedule-period .schedule-view + .journal-days .schedule-date-picker"
           )

    today = Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), s.branch)
    render_patch(view, "#{base}?date=#{today}")
    refute has_element?(view, ".schedule-today")
    render_click(element(view, "#schedule-period [aria-label='Следующий месяц']"))
    render_click(element(view, ".schedule-today"))
    assert has_element?(view, "th[aria-current=date]", to_string(today.day))
    refute has_element?(view, ".schedule-today")

    refute has_element?(view, "thead tr:nth-child(2) th small")
    refute has_element?(view, "#schedule-filter-specialization")

    render_patch(view, "#{base}?date=#{next}&week=1&view=week&specialization=legacy-filter")

    assert has_element?(view, "[data-plan=dated] #schedule-cell-#{employee.id}-#{next}")

    render_patch(view, "#{base}?date=#{closed}&view=week")

    assert has_element?(
             view,
             "[data-plan=off] #schedule-cell-#{employee.id}-#{closed}",
             "Выходной"
           )

    assert has_element?(view, "[data-plan=none] #schedule-cell-#{other.id}-#{closed}")

    {:ok, filtered, _} = live(conn, "#{base}?date=#{s.day}&view=week")
    filtered |> element(".schedule-availability a", "С графиком") |> render_click()
    assert assert_patch(filtered) =~ "availability=with"
    assert has_element?(filtered, "tbody th", employee.name)
    refute has_element?(filtered, "tbody th", other.name)

    filtered |> form("#schedule-filters", %{"search" => "крылов"}) |> render_change()
    assert has_element?(filtered, ".work-schedule-none")

    past = Date.add(Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), s.branch), -14)
    rule(s, employee, %{kind: :shift, day: past, starts_at: ~T[10:00:00], ends_at: ~T[14:00:00]})
    {:ok, history, _} = live(conn, "#{base}?date=#{past}&view=week")
    assert has_element?(history, "[data-plan=dated] .schedule-plan-preview", "10:00–14:00")
    refute has_element?(history, "#schedule-cell-#{employee.id}-#{past}")
    refute has_element?(history, "#staff-more-#{employee.id}")
  end

  test "plan matches authorized employee contacts without putting the query in navigation URLs" do
    s = studio("work-schedule-contact-search")
    employee = performer(s, "Алёна Орлова")
    other = performer(s, "Иван Крылов")
    remote_branch = add_branch(s, "Другая локация")
    remote_employee = performer(s, "Мария Соколова", remote_branch)
    trainer_account = account()
    grant(s.owner, s.org, trainer_account, :performer, [s.branch])

    assert {:ok, _} =
             Catalog.link_performer_account(s.owner.id, s.org.id, employee.id, trainer_account.id)

    assert {:ok, _} = Workplace.provision_address(trainer_account.id, "anna.coach@example.test")
    phone = "8 (912) 112-21-23"
    remote_phone = "8 (912) 112-21-24"

    for {person, branch, number} <- [
          {employee, s.branch, phone},
          {remote_employee, remote_branch, remote_phone}
        ] do
      assert {:ok, _} =
               StaffPersonnel.save(
                 s.owner.id,
                 s.org.id,
                 branch.id,
                 {:performer, person.id},
                 %{"phone" => number},
                 :new
               )
    end

    base = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule"
    path = "#{base}?date=#{s.day}&view=week"
    assert {:ok, view, html} = live(staff_conn(s.owner), path)
    refute html =~ "anna.coach@example.test"
    refute html =~ "79121122123"

    for search <- [
          "алена",
          "АЛЁНА",
          "АЛЕ\u0308НА",
          "ANNA.COACH",
          phone,
          "+7 912 112 21 23",
          "79121122123",
          "9121122123",
          "8912112212",
          "7912112212",
          "8 912",
          "112-21-23"
        ] do
      view |> form("#schedule-filters", %{"search" => search}) |> render_change()
      assert has_element?(view, "tbody th", employee.name)
      refute has_element?(view, "tbody th", other.name)
    end

    view |> element("a[aria-label='Следующая неделя']") |> render_click()
    refute assert_patch(view) =~ "search="
    assert has_element?(view, "tbody th", employee.name)
    refute has_element?(view, "tbody th", other.name)

    view |> form("#schedule-filters", %{"search" => remote_phone}) |> render_change()
    assert has_element?(view, ".work-schedule-none")
    view |> element("#schedule-filters button[aria-label='Сбросить']") |> render_click()
    assert has_element?(view, "tbody th", other.name)

    administrator = account()
    grant(s.owner, s.org, administrator, :admin, [s.branch])
    assert {:ok, restricted, _} = live(staff_conn(administrator), path)

    for search <- ["anna.coach", phone] do
      restricted |> form("#schedule-filters", %{"search" => search}) |> render_change()
      assert has_element?(restricted, ".work-schedule-none")
    end
  end

  test "reset removes legacy plan filters from the address before a reload" do
    s = studio("work-schedule-legacy-search")
    employee = performer(s, "Анна Орлова")
    other = performer(s, "Иван Крылов")
    conn = staff_conn(s.owner)
    base = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule"
    query = URI.encode_query(%{"search" => "орлова", "specialization" => "legacy"})

    assert {:ok, view, _} = live(conn, "#{base}?#{query}")
    assert has_element?(view, "tbody th", employee.name)
    refute has_element?(view, "tbody th", other.name)

    view |> element("#schedule-filters button[aria-label='Сбросить']") |> render_click()
    assert_patch(view, base)
    assert {:ok, reloaded, _} = live(conn, base)
    assert has_element?(reloaded, "tbody th", other.name)
  end

  test "actual records de-duplicate group seats, exclude buffers from totals and hide other branch records" do
    s = studio("work-schedule-actual")
    employee = performer(s, "Тренер Смены")
    original = shift(s, employee)
    other_branch = add_branch(s, "Закрытая локация")
    offer(s, employee, other_branch)
    shift(s, employee, %{}, other_branch)

    individual = selection(s, moment(s, ~T[10:00:00]), employee)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "actual-booking", s.customer.id, [individual])

    cross = %{selection(s, moment(s, ~T[11:00:00]), employee) | branch_id: other_branch.id}

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "other-branch", s.customer.id, [cross])

    %{sessions: [group]} = series(s, employee, [moment(s, ~T[13:00:00])])

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "actual-two-seats", s.customer.id, [
               %{branch_id: s.branch.id, session_id: group.id, seats: 2}
             ])

    assert {:ok, _} =
             Scheduling.save_rule(
               s.owner.id,
               s.org.id,
               s.branch.id,
               employee.id,
               %{ends_at: ~T[12:00:00]},
               original.id
             )

    base = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}"
    conn = staff_conn(s.owner)
    {:ok, view, _} = live(conn, base <> "/work-schedule?date=#{s.day}&view=week")

    refute has_element?(view, "header .schedule-mode")
    assert has_element?(view, "#schedule-period .schedule-mode + .schedule-view")
    assert has_element?(view, ".schedule-mode button[aria-pressed=true]", "План")
    view |> element(".schedule-mode button", "Факт") |> render_click()
    assert has_element?(view, ".schedule-mode button[aria-pressed=true]", "Факт")
    refute has_element?(view, ".schedule-mode a")
    assert has_element?(view, ".schedule-legend li:nth-child(1)", "Занят занятиями")
    assert has_element?(view, ".schedule-legend li:nth-child(2)", "Свободно")
    assert has_element?(view, ".schedule-legend li:nth-child(3)", "Недоступно")
    refute has_element?(view, ".schedule-legend li:nth-child(4)")
    cell = "#schedule-actual-#{employee.id}-#{s.day}"
    assert has_element?(view, booked_interval(cell, "10:00–10:30"))
    assert has_element?(view, booked_interval(cell, "13:00–13:30"))
    assert has_element?(view, cell <> " [data-kind=free] > strong", "Свободно")
    assert has_element?(view, cell <> " [data-kind=free] > span", "08:00–09:45")
    assert has_element?(view, cell <> " [data-kind=reserved]", "09:45–10:00")
    assert has_element?(view, cell <> " [data-kind=blocked]", "10:45–11:45")
    assert has_element?(view, cell <> " .schedule-actual-note", "Вне графика")
    assert has_element?(view, ".work-schedule-person-total", "2 зап.")
    assert has_element?(view, ".work-schedule-person-total", "1 ч")
    refute render(view) =~ s.customer.name

    html = render(element(view, cell))
    assert {free, _} = :binary.match(html, "08:00–09:45")
    assert {booked, _} = :binary.match(html, "10:00–10:30")
    assert free < booked

    assert {:error, {:live_redirect, %{to: journal_url}}} =
             view |> element(cell <> " a[data-kind=free]", "08:00–09:45") |> render_click()

    assert %{"starts" => starts, "staff_id" => staff_id, "day" => day} =
             URI.decode_query(URI.parse(journal_url).query)

    assert starts == "#{s.day}T08:00"
    assert staff_id == to_string(employee.id)
    assert day == to_string(s.day)
  end

  test "fact preserves its period and common filters and offers activity filtering and sorting" do
    s = studio("work-schedule-fact-filters")
    booked = performer(s, "Анна Запись")
    free = performer(s, "Иван Свободен")
    shift(s, booked, %{ends_at: ~T[11:00:00]})
    shift(s, free)
    request = selection(s, moment(s, ~T[09:00:00]), booked)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "fact-booked", s.customer.id, [request])

    url =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule?date=#{s.day}&view=week"

    {:ok, view, _} = live(staff_conn(s.owner), url)

    assert has_element?(
             view,
             "#schedule-filter-toggle[popovertarget='schedule-filter-panel']",
             "Фильтры"
           )

    assert has_element?(view, "#schedule-filters .work-filter-row > .work-field #schedule-search")
    refute has_element?(view, "#schedule-filter-panel #schedule-search")
    assert has_element?(view, "#schedule-filter-panel #schedule-staff-trigger")
    assert has_element?(view, "#schedule-filter-panel #schedule-filter-position button")
    assert has_element?(view, "#schedule-filter-panel .schedule-availability", "С графиком")

    view |> form("#schedule-filters", %{"search" => "Анна"}) |> render_change()
    view |> element(".schedule-mode button", "Факт") |> render_click()
    assert has_element?(view, ".schedule-view [aria-current=true]", "Неделя")
    assert has_element?(view, "#schedule-search[value='Анна']")
    assert has_element?(view, "#schedule-filter-panel .schedule-activity-controls", "Свободно")
    assert has_element?(view, "#schedule-filters #schedule-filter-sort button")
    refute has_element?(view, "tbody th", free.name)

    view |> form("#schedule-filters", %{"sort" => "free", "search" => "Анна"}) |> render_change()
    assert assert_patch(view) =~ "sort=free"
    assert has_element?(view, "#schedule-search[value='Анна']")

    view |> element("#schedule-filters button[aria-label='Сбросить']") |> render_click()
    refute assert_patch(view) =~ "sort="
    view |> form("#schedule-filters", %{"sort" => "free"}) |> render_change()
    assert assert_patch(view) =~ "sort=free"
    assert has_element?(view, "tbody tr:first-child th", free.name)

    view |> element(".schedule-activity-controls a", "Занят занятиями") |> render_click()
    assert assert_patch(view) =~ "activity=busy"
    assert has_element?(view, "tbody th", booked.name)
    refute has_element?(view, "tbody th", free.name)
  end

  test "fact combines adjacent activities and opens only the permitted visit and session details" do
    s = managed_studio("work-schedule-activities")
    employee = performer(s)
    shift(s, employee)

    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])

    assert {:ok, _} =
             Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
               buffer_before_minutes: 0,
               buffer_after_minutes: 0
             })

    assert {:ok, group_service} =
             Catalog.create_service(s.owner.id, s.org.id, %{
               name: "Group Stretch",
               category_id: s.service.category_id,
               service_type: "group",
               capacity: 3,
               duration_minutes: 30
             })

    offer(%{s | service: group_service}, employee, s.branch)
    substitute = performer(%{s | service: group_service}, "Substitute")
    shift(s, substitute)

    assert {:ok, [default_space]} =
             Ritmica.Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               address: "Тестовый адрес",
               spaces: [%{id: default_space.id}, %{name: "Студия растяжки"}]
             })

    assert {:ok, [_, group_space]} =
             Ritmica.Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)

    individual =
      s
      |> selection(moment(s, ~T[10:00:00]), employee)
      |> Map.put(:space_id, default_space.id)

    assert {:ok, [booking]} =
             Bookings.book(s.owner.id, s.org.id, "fact-visit", s.customer.id, [individual])

    assert {:ok, %{sessions: [group]}} =
             Scheduling.create_series(s.owner.id, s.org.id, s.branch.id, group_service.id, %{
               name: "Stretch",
               sessions: [
                 %{
                   performer_id: employee.id,
                   starts_at: moment(s, ~T[10:30:00]),
                   space_id: group_space.id
                 }
               ]
             })

    url =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule?date=#{s.day}&view=week&mode=actual"

    conn = staff_conn(s.owner)
    {:ok, view, _} = live(conn, url)
    cell = "#schedule-actual-#{employee.id}-#{s.day}"
    merged = cell <> " button[data-kind=booked][aria-label$='10:00–11:00']"
    assert has_element?(view, merged <> " time:first-child", "10:00")
    assert has_element?(view, merged <> " time:last-child", "11:00")
    refute has_element?(view, booked_interval(cell, "10:00–10:30"))
    assert has_element?(view, cell <> " [popover] li:nth-child(1)", "Pilates")
    assert has_element?(view, cell <> " [popover] li:nth-child(2)", "Group Stretch")
    assert has_element?(view, cell <> " [popover] li:nth-child(2)", "Занято 0 · Свободно 3")

    assert has_element?(
             view,
             cell <> " [popover] li:nth-child(2)",
             "Студия растяжки · #{s.branch.name}"
           )

    assert has_element?(view, ".work-schedule-person-total", "2 зап.")
    assert has_element?(view, ".work-schedule-person-total", "1 ч")
    refute render(view) =~ s.customer.name

    {:ok, filtered, _} = live(conn, url <> "&space=#{group_space.id}")

    assert has_element?(
             filtered,
             cell <> ~s( a[data-kind=booked][title="Group Stretch · Студия растяжки"])
           )

    refute has_element?(filtered, cell <> ~s( [data-kind=booked][title*="Pilates"]))

    href = fn selector, text ->
      view
      |> element(cell <> " " <> selector, text)
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("a")
      |> LazyHTML.attribute("href")
      |> hd()
    end

    direct = href.("li:nth-child(1) a.schedule-activity-link", "Pilates")
    assert direct =~ "/work-schedule?"
    assert direct =~ "record=#{booking}"
    {:ok, visit, _} = live(conn, direct)
    assert has_element?(visit, "#visit-sheet.schedule-record-drawer")
    assert has_element?(visit, "#schedule-grid")
    refute has_element?(visit, "#visit-actions-#{booking}-form")

    {:ok, move, _} = live(conn, href.("li:nth-child(1) a.schedule-activity-replace", "Заменить"))
    assert has_element?(move, "#visit-actions-#{booking}-form")
    assert has_element?(move, "#journal-editor-entry-performer")

    {:ok, group_view, _} =
      live(conn, href.("li:nth-child(2) a.schedule-activity-link", "Group Stretch"))

    assert has_element?(group_view, ".group-session-layout")
    assert has_element?(group_view, "#schedule-session-drawer h2", "Group Stretch")

    limited = account("Fact reader")
    grant(s.owner, s.org, limited, :admin, [s.branch])

    assert {:ok, :admin} =
             Ritmica.Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"groups" => false, "reschedule" => false},
               :any
             )

    {:ok, reader, _} = live(staff_conn(limited), url)
    assert has_element?(reader, merged)
    assert has_element?(reader, cell <> " [popover] .schedule-activity-link", "Pilates")
    refute has_element?(reader, cell <> " [popover] .schedule-activity-link", "Group Stretch")
    refute has_element?(reader, cell <> " [popover] .schedule-activity-replace")

    replacement = href.("li:nth-child(2) a.schedule-activity-replace", "Заменить")
    assert replacement =~ "record=#{group.id}"
    assert replacement =~ "record_edit=1"
    {:ok, replace, _} = live(conn, replacement)
    assert has_element?(replace, "#schedule-session-drawer.schedule-session-editor")
    assert has_element?(replace, "#schedule-session-drawer.wide-editor > .ritmica-dialog-close")
    assert has_element?(replace, "#schedule-grid")

    replace
    |> form("#schedule-session-#{group.id}-trainer-form", %{"trainer" => to_string(substitute.id)})
    |> render_submit()

    assert has_element?(replace, "#group-session-notice", "Исполнитель заменён.")
    assert fact_row(s, Session, id: group.id).performer_id == substitute.id

    substitute_cell = "#schedule-actual-#{substitute.id}-#{s.day}"
    refute has_element?(replace, merged)
    assert has_element?(replace, booked_interval(cell, "10:00–10:30"))
    assert has_element?(replace, booked_interval(substitute_cell, "10:30–11:00"))

    render_click(element(replace, "#schedule-session-drawer [data-group-close]"))
    render_click(element(replace, "#schedule-session-drawer [data-group-close]"))
    assert has_element?(replace, substitute_cell <> " a.schedule-activity-direct")
    render_click(element(replace, substitute_cell <> " a.schedule-activity-direct"))
    assert has_element?(replace, "#group-seat-count", "Свободно 3")
    render_click(element(replace, "#schedule-add-client"))
    replace |> form("#group-participant-search", %{"q" => s.customer.name}) |> render_change()
    render_click(element(replace, "#group-customer-#{s.customer.id}"))
    assert replace |> form("#group-participant-book") |> render_submit() =~ "Участник записан."
    assert has_element?(replace, "#group-seat-count", "Свободно 2")
    assert fact_row(s, Booking, session_id: group.id).customer_id == s.customer.id

    past_day = Date.add(s.day, -14)

    assert {:ok, %{sessions: [past]}} =
             Scheduling.create_series(s.owner.id, s.org.id, s.branch.id, group_service.id, %{
               name: "Past group",
               sessions: [
                 %{
                   space_id: group_space.id,
                   performer_id: employee.id,
                   starts_at: moment(s, ~T[10:30:00], past_day)
                 }
               ]
             })

    assert {:ok, %{sessions: [past_personal]}} =
             Scheduling.create_series(s.owner.id, s.org.id, s.branch.id, s.service.id, %{
               name: "Past personal appointment",
               kind: :personal,
               sessions: [
                 %{
                   performer_id: employee.id,
                   starts_at: moment(s, ~T[09:00:00], past_day),
                   space_id: default_space.id,
                   capacity: 1
                 }
               ]
             })

    {:ok, previous, _} = live(conn, String.replace(url, to_string(s.day), to_string(past_day)))
    past_cell = "#schedule-actual-#{employee.id}-#{past_day}"

    assert has_element?(
             previous,
             past_cell <>
               " a.schedule-activity-direct[href*='record=#{past.id}'][href*='record_kind=group']"
           )

    assert has_element?(previous, booked_interval(past_cell, "09:00–09:30"))

    assert has_element?(
             previous,
             past_cell <>
               " a.schedule-activity-direct[href*='record=#{past_personal.id}'][href*='record_kind=personal']"
           )

    refute has_element?(previous, past_cell <> " [popover] .schedule-activity-replace")
    refute has_element?(previous, past_cell <> " a[data-kind=free]")
    assert has_element?(previous, past_cell <> " span[data-kind=free] > strong", "Свободно")
    assert has_element?(previous, past_cell <> " span[data-kind=free] > span", "08:00–09:00")
  end

  test "fact exposes only the available gaps between bookings outside shifts" do
    s = managed_studio("work-schedule-fact-gaps")
    employee = performer(s)

    assert {:ok, other_branch} =
             Organizations.create_branch(s.owner.id, s.org.id, %{
               name: "Other location",
               time_zone: s.branch.time_zone,
               address: "Тестовая улица, 1"
             })

    offer(s, employee, other_branch)
    shift(s, employee, %{}, other_branch)
    rule(s, employee, %{kind: :break, day: s.day, starts_at: ~T[12:00:00], ends_at: ~T[12:30:00]})

    for {starts_at, ends_at, key} <- [
          {~T[10:00:00], ~T[10:30:00], "first"},
          {~T[14:00:00], ~T[14:30:00], "last"}
        ] do
      spec = %{
        performer_id: employee.id,
        starts_at: moment(s, starts_at),
        ends_at: moment(s, ends_at)
      }

      assert {:ok, [_]} =
               Groups.create_work_schedule_entry(
                 s.owner.id,
                 s.org.id,
                 s.branch.id,
                 s.service.id,
                 spec,
                 s.customer.id,
                 :later,
                 key
               )
    end

    cross = %{selection(s, moment(s, ~T[11:15:00]), employee) | branch_id: other_branch.id}

    other_customer = %{
      name: "Other customer",
      phone: "+79998887555"
    }

    assert {:ok, customer} =
             Ritmica.Customers.create(s.owner.id, s.org.id, other_branch.id, other_customer)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "fact-cross-gap", customer.id, [cross])

    url =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule?date=#{s.day}&view=week&mode=actual"

    {:ok, view, _} = live(staff_conn(s.owner), url)
    cell = "#schedule-actual-#{employee.id}-#{s.day}"
    assert has_element?(view, cell <> " a[data-kind=free]", "10:45–11:00")
    assert has_element?(view, cell <> " a[data-kind=free]", "12:30–13:45")
    assert has_element?(view, cell <> " [data-kind=blocked]", "11:00–12:00")
    refute has_element?(view, cell <> " [popover]", other_branch.name)
    refute has_element?(view, cell <> " [data-kind=free]", "12:00–12:30")
    refute has_element?(view, cell <> " [data-kind=free]", "08:00")
    refute has_element?(view, cell <> " [data-kind=free]", "20:00")
    refute has_element?(view, cell <> " .schedule-actual-shift")

    limited = account("Fact booker")
    grant(s.owner, s.org, limited, :admin, [s.branch])

    assert {:ok, :admin} =
             Ritmica.Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"edit_schedule" => false},
               :any
             )

    {:ok, reader, _} = live(staff_conn(limited), url)
    assert has_element?(reader, cell <> " span[data-kind=free]", "10:45–11:00")
    refute has_element?(reader, cell <> " a[data-kind=free]")
  end

  test "fact creates a private personal appointment without adding a shift and permits a later booking" do
    s = managed_studio("work-schedule-open-session")
    employee = performer(s)
    public!(s)

    date = s.day

    url =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule?date=#{date}&view=week&mode=actual"

    conn = staff_conn(s.owner)
    {:ok, view, _} = live(conn, url)
    cell = "#schedule-actual-#{employee.id}-#{date}"
    view |> element(cell <> " .schedule-day-booking") |> render_click()
    assert assert_patch(view) =~ "entry=#{employee.id}"

    attrs = %{"service" => to_string(s.service.id), "start" => "15:00", "end" => "15:30"}
    view |> form("#work-schedule-entry-form", %{"entry" => attrs}) |> render_submit()
    assert assert_patch(view) =~ "mode=actual"
    assert render(view) =~ "Занятие создано без клиента."
    assert has_element?(view, cell <> " .schedule-actual-note", "Вне графика")
    assert has_element?(view, booked_interval(cell, "15:00–15:30"))

    assert has_element?(view, cell <> " a.schedule-activity-direct")
    refute has_element?(view, cell <> " [popover]")

    refute has_element?(view, cell <> " [data-kind=free]")
    assert has_element?(view, ".work-schedule-person-total", "1 зап.")
    assert has_element?(view, ".work-schedule-person-total", "30 мин.")
    assert {:ok, []} = Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, employee.id)

    session = fact_row(s, Session, performer_id: employee.id)
    assert session.public_booking_mode == :hidden
    assert session.capacity == 1

    view |> element(cell <> " a.schedule-activity-direct") |> render_click()
    appointment_url = assert_patch(view)

    assert appointment_url =~ "/work-schedule?"
    assert appointment_url =~ "record=#{session.id}"
    assert has_element?(view, "#schedule-session-drawer .group-session-participants")

    {:ok, busy, _} = live(conn, url <> "&activity=busy")
    assert has_element?(busy, booked_interval(cell, "15:00–15:30"))
    {:ok, free, _} = live(conn, url <> "&activity=free")
    refute has_element?(free, cell)

    assert {:ok, []} =
             Ritmica.OrganizationStorage.run(s.org.id, fn ->
               BookingWeek.read(
                 s.org.id,
                 s.branch.id,
                 s.service.id,
                 employee.id,
                 date,
                 date,
                 moment(s, ~T[10:00:00])
               )
             end)

    render_click(element(view, "#schedule-add-client"))
    assert has_element?(view, "#group-participant-query")
    view |> form("#group-participant-search", %{"q" => s.customer.name}) |> render_change()
    render_click(element(view, "#group-customer-#{s.customer.id}"))
    assert view |> form("#group-participant-book") |> render_submit() =~ "Клиент записан."
    assert has_element?(view, "#group-seat-count", "Записано")
    refute has_element?(view, "#schedule-add-client")
    assert fact_row(s, Booking, session_id: session.id).customer_id == s.customer.id

    render_click(element(view, "#schedule-session-drawer [data-group-close]"))
    assert has_element?(view, booked_interval(cell, "15:00–15:30"))
    assert has_element?(view, ".work-schedule-person-total", "1 зап.")
    refute has_element?(view, cell <> " [data-kind=free]")
  end

  test "fact immediately books a selected client and requires confirmation to accept cash" do
    s = managed_studio("work-schedule-immediate")
    employee = performer(s)
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:payments])

    url =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule?date=#{s.day}&view=week&mode=actual"

    {:ok, view, _} = live(staff_conn(s.owner), url)
    cell = "#schedule-actual-#{employee.id}-#{s.day}"
    view |> element(cell <> " .schedule-day-booking") |> render_click()

    selector = "#work-schedule-entry-form"

    view
    |> form(selector, %{"entry" => %{"start" => "14:00", "end" => "14:30"}})
    |> render_submit()

    assert has_element?(view, "#work-schedule-entry-service-search-error", "Выберите услугу")

    attrs = %{
      "service" => to_string(s.service.id),
      "start" => "14:00",
      "end" => "14:30",
      "immediate" => "true"
    }

    view |> form(selector, %{"entry" => attrs}) |> render_change()
    view |> form(selector, %{"entry" => %{"query" => "Client"}}) |> render_change()
    assert has_element?(view, "#work-schedule-entry-customer-#{s.customer.id}")
    render_click(element(view, "#work-schedule-entry-customer-#{s.customer.id}"))

    booking = %{"payment" => "cash"}
    view |> form(selector, %{"entry" => booking}) |> render_change()
    view |> form(selector, %{"entry" => booking}) |> render_submit()
    assert has_element?(view, "#work-schedule-entry-payment-error", "Подтвердите получение")
    refute fact_row(s, Session, performer_id: employee.id)

    view |> form(selector, %{"entry" => Map.put(booking, "received", "true")}) |> render_submit()
    assert render(view) =~ "Клиент записан."
    assert has_element?(view, booked_interval(cell, "14:00–14:30"))
    assert fact_row(s, Booking, customer_id: s.customer.id).session_id

    assert {:ok, [%{kind: :charge, amount_minor: 150_000}]} =
             Payments.journal(s.owner.id, s.org.id, s.branch.id)
  end

  test "fact asks to reconfirm cash if the new client changes on submission" do
    s = managed_studio("work-schedule-reconfirm-cash")
    employee = performer(s)
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:payments])

    url =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule?date=#{s.day}&view=week&mode=actual"

    {:ok, view, _} = live(staff_conn(s.owner), url)
    cell = "#schedule-actual-#{employee.id}-#{s.day}"
    render_click(element(view, cell <> " .schedule-day-booking"))

    selector = "#work-schedule-entry-form"
    phone = "+79990001316"

    view
    |> form(selector,
      entry: %{
        "service" => to_string(s.service.id),
        "immediate" => "true",
        "start" => "14:00",
        "end" => "14:30"
      }
    )
    |> render_change()

    view |> form(selector, entry: %{"query" => phone}) |> render_change()
    render_click(element(view, "#work-schedule-entry-customer-create"))

    view
    |> form(selector,
      entry: %{
        "payment" => "cash",
        "client" => %{"first_name" => "Анна", "last_name" => "Иванова"}
      }
    )
    |> render_change()

    view |> form(selector, entry: %{"received" => "true"}) |> render_change()
    assert has_element?(view, "#work-schedule-entry-received[checked]")

    view
    |> form(selector, entry: %{"received" => "true", "client" => %{"last_name" => "Петрова"}})
    |> render_submit()

    assert has_element?(view, "#work-schedule-entry-payment-error", "Подтвердите получение")
    refute has_element?(view, "#work-schedule-entry-received[checked]")
    refute fact_row(s, Session, performer_id: employee.id)
    refute fact_row(s, Ritmica.Customers.Customer, phone: phone)
    assert {:ok, []} = Payments.journal(s.owner.id, s.org.id, s.branch.id)

    view |> form(selector, entry: %{"received" => "true"}) |> render_submit()

    assert has_element?(view, "#work-schedule-entry-saved", "Клиент записан.")
    assert fact_row(s, Ritmica.Customers.Customer, phone: phone).name == "Анна Петрова"

    assert {:ok, [%{kind: :charge, amount_minor: 150_000}]} =
             Payments.journal(s.owner.id, s.org.id, s.branch.id)
  end

  test "fact can create a client and books them only if the selected time is available" do
    s = managed_studio("work-schedule-new-client")
    employee = performer(s)

    url =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule?date=#{s.day}&view=week&mode=actual"

    {:ok, view, _} = live(staff_conn(s.owner), url)
    cell = "#schedule-actual-#{employee.id}-#{s.day}"
    render_click(element(view, cell <> " .schedule-day-booking"))

    selector = "#work-schedule-entry-form"
    phone = "+79990001312"

    attrs = %{
      "service" => to_string(s.service.id),
      "immediate" => "true",
      "start" => "14:00",
      "end" => "14:30"
    }

    view |> form(selector, entry: attrs) |> render_change()
    view |> form(selector, entry: %{"query" => phone}) |> render_change()
    render_click(element(view, "#work-schedule-entry-customer-create"))
    assert has_element?(view, "#work-schedule-entry-client-phone[value='#{phone}']")

    view
    |> form(selector, entry: %{"client" => %{"first_name" => "Новый", "last_name" => "Клиент"}})
    |> render_submit()

    assert has_element?(view, "#work-schedule-entry-saved", "Клиент записан.")
    assert fact_row(s, Ritmica.Customers.Customer, phone: phone).name == "Новый Клиент"

    render_click(element(view, cell <> " .schedule-day-booking"))
    other_phone = "+79990001313"
    view |> form(selector, entry: attrs) |> render_change()
    view |> form(selector, entry: %{"query" => other_phone}) |> render_change()
    render_click(element(view, "#work-schedule-entry-customer-create"))

    view
    |> form(selector, entry: %{"client" => %{"first_name" => "Черновик"}})
    |> render_submit()

    assert has_element?(view, selector <> " [role=alert]")
    refute fact_row(s, Ritmica.Customers.Customer, phone: other_phone)
  end

  test "fact keeps payment holds and pending cancellations reserved" do
    s = managed_studio("work-schedule-reserved-sessions")
    employee = performer(s)
    shift(s, employee)

    create = fn from, until, customer, key ->
      spec = %{performer_id: employee.id, starts_at: moment(s, from), ends_at: moment(s, until)}

      Groups.create_work_schedule_entry(
        s.owner.id,
        s.org.id,
        s.branch.id,
        s.service.id,
        spec,
        customer,
        :later,
        key
      )
    end

    assert {:ok, [held]} = create.(~T[10:00:00], ~T[10:30:00], s.customer.id, "held")
    assert {:ok, [closing]} = create.(~T[11:00:00], ~T[11:30:00], nil, "closing")

    journal_path =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}&view=day"

    conn = staff_conn(s.owner)
    personal_window = "#journal-calendar[data-calendar*='personal-window-#{closing}']"
    {:ok, journal, _} = live(conn, journal_path)
    assert has_element?(journal, personal_window)

    assert {:ok, operation} =
             Ritmica.ShiftCancellations.preview_session(
               s.owner.id,
               s.org.id,
               closing,
               "Cancelled"
             )

    assert {:ok, _} =
             Ritmica.Access.run(s.owner.id, s.org.id, :schedule, fn _ ->
               Repo.get_by!(Booking, session_id: held)
               |> Ecto.Changeset.change(payment_hold: true)
               |> Repo.update!()

               Repo.get!(ShiftCancellation, operation.id)
               |> Ecto.Changeset.change(status: :running)
               |> Repo.update!()

               Repo.insert(%ShiftItem{
                 organization_id: s.org.id,
                 session_id: closing,
                 cancellation_id: operation.id,
                 status: :pending
               })
             end)

    {:ok, fresh_journal, _} = live(conn, journal_path)
    refute has_element?(fresh_journal, personal_window)
    render_click(journal, "calendar-open", %{"id" => "personal-window-#{closing}"})
    refute has_element?(journal, "#new-booking-sheet")
    assert render(journal) =~ "Это время больше недоступно для записи."

    url =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule?date=#{s.day}&view=week&mode=actual"

    {:ok, view, _} = live(conn, url)
    cell = "#schedule-actual-#{employee.id}-#{s.day}"
    assert has_element?(view, cell <> " [data-kind=reserved]", "09:45–11:45")
    refute has_element?(view, cell <> " [data-kind=booked]")
    refute has_element?(view, cell <> " [popover]")
    assert has_element?(view, ".work-schedule-person-total", "0 зап.")
  end

  test "fact entry rejects a day off, authorization failures and occupancy conflicts and safely replays" do
    s = managed_studio("work-schedule-entry-conflict")
    employee = performer(s)
    closed = Date.add(s.day, 1)
    rule(s, employee, %{kind: :closed, day: closed})

    command = fn actor, day, key ->
      spec = %{
        performer_id: employee.id,
        starts_at: moment(s, ~T[16:00:00], day),
        ends_at: moment(s, ~T[17:00:00], day)
      }

      Groups.create_work_schedule_entry(
        actor,
        s.org.id,
        s.branch.id,
        s.service.id,
        spec,
        nil,
        :later,
        key
      )
    end

    assert {:error, :forbidden} = command.(account("Outsider").id, s.day, "fact-denied")
    assert {:error, {:unavailable, _}} = command.(s.owner.id, closed, "fact-closed")
    assert {:ok, [id]} = command.(s.owner.id, s.day, "fact-created")
    assert {:ok, [^id]} = command.(s.owner.id, s.day, "fact-created")
    assert {:error, {:unavailable, _}} = command.(s.owner.id, s.day, "fact-overlap")
  end

  test "fact shares the plan's date header for the week and month" do
    s = studio("schedule-shared-header")
    performer(s)
    conn = staff_conn(s.owner)
    today = Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), s.branch)
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule"
    header = "#schedule-grid thead"

    for {period, days} <- [{"week", 7}, {"month", Date.days_in_month(today)}] do
      {:ok, view, _} = live(conn, "#{path}?date=#{today}&view=#{period}")
      plan_header = render(element(view, header))
      view |> element(".schedule-mode button", "Факт") |> render_click()
      assert has_element?(view, ".schedule-mode button[aria-pressed=true]", "Факт")
      assert render(element(view, header)) == plan_header
      view |> element(".schedule-mode button", "План") |> render_click()
      assert has_element?(view, ".schedule-mode button[aria-pressed=true]", "План")
      assert render(element(view, header)) == plan_header
      assert has_element?(view, header <> " th.schedule-period-heading[colspan='#{days}'] > span")
      assert has_element?(view, header <> " th[aria-current=date] > b", to_string(today.day))
      assert has_element?(view, header <> " tr:nth-child(2) th.is-weekend")
      refute has_element?(view, header <> " tr:nth-child(2) th small")
    end
  end

  test "fact compacts shift times while keeping exact and split intervals available" do
    s = managed_studio("schedule-actual-shift-summary")
    whole = performer(s, "Whole shift")
    fractional = performer(s, "Fractional shift")
    split = performer(s, "Split shift")
    day = s.day

    shift(s, whole, %{starts_at: ~T[09:00:00], ends_at: ~T[18:00:00]})
    shift(s, fractional, %{starts_at: ~T[09:15:00], ends_at: ~T[18:00:00]})
    shift(s, split, %{starts_at: ~T[10:00:00], ends_at: ~T[17:30:00]})
    rule(s, split, %{kind: :break, day: day, starts_at: ~T[12:30:00], ends_at: ~T[13:15:00]})

    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule"
    {:ok, view, _} = live(staff_conn(s.owner), "#{path}?date=#{day}&view=month&mode=actual")
    summary = fn person -> "#schedule-actual-#{person.id}-#{day} .schedule-actual-shift" end
    visible_line = " .schedule-actual-shift-line[aria-hidden=true]"

    assert has_element?(view, summary.(whole) <> visible_line, "09–18 · 9 ч.")

    assert has_element?(
             view,
             summary.(whole) <> "[title='09:00–18:00 · 9 ч.'] > .work-sr-only",
             "09:00–18:00 · 9 ч."
           )

    assert has_element?(view, summary.(fractional) <> visible_line, "09:15–18:00")

    assert has_element?(
             view,
             summary.(fractional) <> " .schedule-actual-shift-duration",
             "8 ч. 45 мин."
           )

    assert has_element?(view, summary.(split) <> visible_line, "10:00–12:30")

    assert has_element?(
             view,
             summary.(split) <> visible_line <> " + .schedule-actual-shift-line",
             "13:15–17:30"
           )

    assert has_element?(
             view,
             summary.(split) <> "[title='10:00–12:30, 13:15–17:30 · 6 ч. 45 мин.']"
           )
  end

  test "one month, today and day editing use the selected branch and keep the schedule open" do
    studio = studio("schedule-grid-editor")
    person = performer(studio, "Сотрудник")
    conn = staff_conn(studio.owner)
    path = "/panel/companies/#{studio.org.id}/locations/#{studio.branch.id}/work-schedule"
    {:ok, view, _} = live(conn, path <> "?month=2028-02&staff=#{person.id}")
    assert has_element?(view, "th[scope=colgroup]", "февраль 2028")
    refute has_element?(view, "th[scope=colgroup]", "март")
    assert has_element?(view, "#schedule-cell-#{person.id}-2028-02-29")

    assert has_element?(view, "#schedule-period span.schedule-period-label", "февраль 2028")
    refute has_element?(view, "#schedule-period [popovertarget]")
    {:ok, view, _} = live(conn, path <> "?staff=#{person.id}")
    today = Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), studio.branch)
    assert has_element?(view, "th[aria-current=date]", to_string(today.day))
    target = "#schedule-cell-#{person.id}-#{today}"
    view |> element(target) |> render_click()
    assert has_element?(view, "#staff-schedule-dialog time[datetime='#{today}']")
    refute has_element?(view, "#staff-plan-delete-shift")
    view |> element("#staff-schedule-dialog button", "Отмена") |> render_click()
    assert has_element?(view, target <> ".work-schedule-empty")
    view |> element(target) |> render_click()
    hours = %{"shifts" => %{"0" => %{"from" => "09:00", "to" => "15:00"}}}
    view |> form("#staff-schedule-dialog form", hours) |> render_submit()
    refute has_element?(view, "#staff-schedule-dialog")
    assert has_element?(view, target <> ".work-schedule-shift", "6 ч")
    view |> element(target) |> render_click()
    assert has_element?(view, "#staff-schedule-dialog input[value='15:00']")
    view |> element("#staff-schedule-dialog button", "+ Добавить перерыв") |> render_click()

    view
    |> form("#staff-schedule-dialog form", %{
      "shifts" => %{"0" => %{"from" => "10:00", "to" => "14:00"}},
      "breaks" => %{"0" => %{"from" => "12:00", "to" => "12:30"}}
    })
    |> render_submit()

    assert has_element?(view, target, "3:30")
    assert has_element?(view, ".work-schedule-person-total", "3 ч. 30 мин.")
    {:ok, restored, _} = live(conn, path <> "?view=week&date=#{today}")
    assert has_element?(restored, target, "3:30")
  end

  test "the trash in the shift editor confirms one date and protects an existing booking" do
    s = studio("schedule-trash")
    person = performer(s, "Алёна")
    other = performer(s, "Михаил")
    weekly = shift(s, person)
    other_shift = shift(s, other)
    booked = Date.add(s.day, 7)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "schedule-trash-conflict", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00], booked), person)
             ])

    base = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule"
    {:ok, view, _} = live(staff_conn(s.owner), "#{base}?date=#{s.day}&view=week")
    refute has_element?(view, "#staff-more-#{person.id}")

    cell = "#schedule-cell-#{person.id}-#{s.day}"
    view |> element(cell) |> render_click()
    view |> element("#staff-plan-delete-shift") |> render_click()
    assert has_element?(view, "#staff-plan-delete-confirm", "Алёна")
    refute has_element?(view, "#staff-schedule-form")
    refute has_element?(view, "#staff-plan-delete-shift")
    view |> element("#staff-plan-delete-back") |> render_click()
    assert has_element?(view, "#staff-schedule-form")
    assert has_element?(view, "#staff-plan-delete-shift[phx-mounted]")
    assert has_element?(view, cell <> ".work-schedule-shift")

    view |> element("#staff-plan-available [phx-value-id='#{other.id}']") |> render_click()
    refute has_element?(view, "#staff-plan-delete-shift")
    view |> element("#staff-plan-available [phx-value-id='#{other.id}']") |> render_click()
    view |> element("#staff-plan-delete-shift") |> render_click()
    view |> form("#staff-plan-delete-confirm") |> render_submit()

    refute has_element?(view, "#staff-schedule-dialog")
    assert has_element?(view, "[data-plan=off] #{cell}", "Выходной")
    assert Repo.reload!(weekly) == weekly
    assert Repo.reload!(other_shift) == other_shift

    render_patch(view, "#{base}?date=#{booked}&view=week")
    booked_cell = "#schedule-cell-#{person.id}-#{booked}"
    view |> element(booked_cell) |> render_click()
    view |> element("#staff-plan-delete-shift") |> render_click()
    view |> form("#staff-plan-delete-confirm") |> render_submit()

    assert has_element?(view, "#staff-plan-delete-confirm [role=alert]", "есть записи")
    assert has_element?(view, booked_cell <> ".work-schedule-shift")
  end

  test "own scope restricts the schedule and enforces separate write permission" do
    s = studio("own-work-schedule")
    mine = performer(s, "Своя карточка")
    peer = performer(s, "Коллега")
    actor = account()
    grant(s.owner, s.org, actor, :admin, [s.branch])
    {:ok, _} = Ritmica.Catalog.link_performer_account(s.owner.id, s.org.id, mine.id, actor.id)
    scope = %{"data_scope" => "own", "catalog" => false, "edit_schedule" => true}
    conn = staff_conn(actor)
    base = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}"
    path = base <> "/work-schedule?date=#{s.day}&view=week"
    {:ok, view, _} = live(conn, path)
    view |> element("#schedule-cell-#{peer.id}-#{s.day}") |> render_click()
    assert has_element?(view, "#staff-schedule-dialog")

    {:ok, journal, _} = live(conn, base <> "/journal?new=1&staff_id=#{peer.id}")

    journal
    |> form("#new-journal-entry-form", entry: %{customer_query: "Черновик коллеги"})
    |> render_change()

    assert has_element?(journal, "input[value='Черновик коллеги']")

    {:ok, :admin} =
      Ritmica.Identity.update_role(s.org.created_by_id, s.org.id, :admin, scope, :any)

    refute has_element?(view, "#staff-schedule-dialog")
    refute has_element?(journal, "input[value='Черновик коллеги']")
    refute has_element?(journal, "#new-journal-entry [role=option]", peer.name)
    assert has_element?(journal, "#new-journal-entry-form")
    assert has_element?(view, "tbody th", mine.name)
    refute has_element?(view, "tbody th", peer.name)
    assert has_element?(view, "#schedule-cell-#{mine.id}-#{s.day}")

    hours = [{~T[09:00:00], ~T[12:00:00]}]

    assert {:ok, :saved} =
             Ritmica.Scheduling.change_workdays(
               actor.id,
               s.org.id,
               s.branch.id,
               mine.id,
               :add,
               [s.day],
               hours,
               []
             )

    assert {:error, :not_found} =
             Ritmica.Scheduling.change_workdays(
               actor.id,
               s.org.id,
               s.branch.id,
               peer.id,
               :add,
               [s.day],
               hours,
               []
             )

    assert {:error, :not_found} =
             Ritmica.Scheduling.list_rules(actor.id, s.org.id, s.branch.id, peer.id)

    {:ok, :admin} =
      Ritmica.Identity.update_role(
        s.org.created_by_id,
        s.org.id,
        :admin,
        Map.put(scope, "edit_schedule", false),
        :any
      )

    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "tbody th", mine.name)
    refute has_element?(view, "#schedule-cell-#{mine.id}-#{s.day}")

    assert {:error, :forbidden} =
             Ritmica.Scheduling.change_workdays(
               actor.id,
               s.org.id,
               s.branch.id,
               mine.id,
               :remove,
               [s.day],
               [],
               []
             )
  end

  defp staff_conn(account) do
    email = "work-schedule-#{System.unique_integer([:positive])}@example.test"
    assert {:ok, _} = Workplace.provision_address(account.id, email)
    browser = Workplace.random_token()
    assert {:ok, challenge} = Workplace.issue(email, "staff", browser, {127, 0, 0, 1})

    job =
      Enum.find(all_enqueued(worker: Mail.Worker), fn job ->
        Repo.get!(Mail.SystemDelivery, job.args["delivery_id"]).system_key == challenge
      end)

    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: ^email, text: body}}
    [code] = Regex.run(~r/\b\d{6}\b/, body)
    assert {:ok, token} = Workplace.verify("staff", browser, challenge, code)

    Plug.Test.init_test_session(build_conn(), %{
      "workplace_staff" => token,
      "workplace_browser" => browser
    })
  end

  defp managed_studio(slug) do
    s = provisioned_studio(slug)
    profile = Repo.get!(Ritmica.Organizations.OwnerSetup, s.org.id)

    Repo.update!(
      Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete)
    )

    s
  end

  defp booked_interval(cell, label) do
    "#{cell} [data-kind=booked]:is([aria-label$='#{label}'], [title$='#{label}'])"
  end

  defp fact_row(studio, schema, filters) do
    {:ok, row} =
      Ritmica.Access.run(studio.owner.id, studio.org.id, :schedule, fn _ ->
        {:ok, Repo.get_by(schema, filters)}
      end)

    row
  end
end

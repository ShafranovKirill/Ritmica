defmodule Ritmica.WorkdayTemplateTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest, only: [get: 2]
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures

  alias Ritmica.{Bookings, Catalog, Organizations, Scheduling}
  alias Ritmica.Scheduling.{Calendar, Groups}
  alias RitmicaWeb.WorkdayTemplate

  @endpoint RitmicaWeb.Endpoint

  test "weekly and shift-cycle templates include each day in their selected period" do
    monday = ~D[2028-02-28]
    defaults = WorkdayTemplate.defaults()
    weekly = Map.put(defaults, "pattern", "weekly")
    cycle = Map.put(defaults, "pattern", "cycle")

    assert {:ok, weekly_dates} = WorkdayTemplate.dates(weekly, monday, [])
    assert length(weekly_dates) == 14
    assert {~D[2028-02-28], :working} in weekly_dates
    assert {~D[2028-03-04], :closed} in weekly_dates
    assert {~D[2028-03-12], :closed} in weekly_dates

    assert {:ok, cycle_dates} = WorkdayTemplate.dates(cycle, monday, [])

    assert [
             {~D[2028-02-28], :working},
             {~D[2028-02-29], :working},
             {~D[2028-03-01], :closed},
             {~D[2028-03-02], :closed},
             {~D[2028-03-03], :working} | _
           ] = cycle_dates

    assert {:error, :invalid_workdays} =
             WorkdayTemplate.dates(%{cycle | "working_days" => "0"}, monday, [])
  end

  test "the plan requires replacement confirmation and rolls back every date on a conflict" do
    studio = studio("locked-workday-template")
    person = performer(studio)
    original = shift(studio, person)
    day = studio.day
    tomorrow = Date.add(day, 1)

    assert {:ok, [_]} =
             Bookings.book(
               studio.owner.id,
               studio.org.id,
               "template-conflict",
               studio.customer.id,
               [
                 selection(studio, moment(studio, ~T[10:00:00]), person)
               ]
             )

    changes = [{day, :closed}, {tomorrow, :working}]

    args = [
      studio.owner.id,
      studio.org.id,
      studio.branch.id,
      person.id,
      changes,
      [{~T[09:00:00], ~T[17:00:00]}],
      []
    ]

    assert {:error, :workday_replace_required} =
             apply(
               Scheduling,
               :apply_workday_plan,
               args ++ [[expected_rules: [original], replace: false]]
             )

    assert {:error, :workday_conflict} =
             apply(
               Scheduling,
               :apply_workday_plan,
               args ++ [[expected_rules: [original], replace: true]]
             )

    assert {:ok, [^original]} =
             Scheduling.list_rules(studio.owner.id, studio.org.id, studio.branch.id, person.id)
  end

  test "the day editor previews a recurring plan and lets an excluded date keep its schedule" do
    capture_workplace_mail()
    studio = studio("plan-template-editor")
    person = performer(studio)
    conn = staff_conn(studio.owner, "template-editor@example.test")
    day = Date.beginning_of_week(studio.day)
    next = Date.add(day, 1)
    saturday = Date.add(day, 5)

    path =
      "/panel/companies/#{studio.org.id}/locations/#{studio.branch.id}/work-schedule?view=week&date=#{day}"

    {:ok, view, _} = live(conn, path)

    view |> element("#schedule-cell-#{person.id}-#{day}") |> render_click()
    assert has_element?(view, "#staff-schedule-dialog", "Настройка графика")
    assert has_element?(view, "button[popovertarget='staff-plan-calendar']", "+ Добавить даты")
    assert has_element?(view, "#staff-plan-calendar-picker[data-dates='#{day}'] calendar-multi")
    assert has_element?(view, "input[name='plan[status]'][value='working'][checked]")
    assert has_element?(view, "input[name='plan[status]'][value='closed']")

    view
    |> form("#staff-schedule-dialog form", %{"plan" => %{"pattern" => "cycle"}})
    |> render_change()

    view
    |> form("#staff-schedule-dialog form", %{"plan" => %{"working_days" => "0"}})
    |> render_change()

    assert has_element?(view, "input[name='plan[working_days]'][aria-invalid=true]")
    assert has_element?(view, "#staff-schedule-dialog", "Укажите число от 1 до 56.")

    refute has_element?(
             view,
             "#staff-schedule-dialog",
             "Укажите рабочие дни и проверьте параметры шаблона."
           )

    assert has_element?(view, "#staff-schedule-dialog button[disabled]", "Сохранить")

    view
    |> form("#staff-schedule-dialog form", %{"plan" => %{"pattern" => "weekly"}})
    |> render_change()

    assert has_element?(view, "#staff-schedule-dialog [data-date='#{saturday}']", "Выходной")
    assert has_element?(view, "#staff-schedule-dialog input[name='plan[weeks]'][value='2']")

    view
    |> element(
      "#staff-schedule-dialog [data-date='#{next}'] button[aria-label='Исключить #{Elixir.Calendar.strftime(next, "%d.%m.%Y")}']"
    )
    |> render_click()

    assert has_element?(view, "#staff-schedule-dialog [data-date='#{next}'][data-selected=false]")

    view
    |> form("#staff-schedule-dialog form", %{
      "shifts" => %{"0" => %{"from" => "09:00", "to" => "16:00"}}
    })
    |> render_submit()

    refute has_element?(view, "#staff-schedule-dialog")

    assert {:ok, rules} =
             Scheduling.list_rules(studio.owner.id, studio.org.id, studio.branch.id, person.id)

    assert length(rules) == 13
    assert Enum.any?(rules, &(&1.day == day && &1.kind == :shift && &1.ends_at == ~T[16:00:00]))
    assert Enum.any?(rules, &(&1.day == saturday && &1.kind == :closed))
    refute Enum.any?(rules, &(&1.day == next))
  end

  test "the plan refuses forged past dates and anchors the bulk editor on the branch's current date" do
    capture_workplace_mail()
    studio = studio("plan-past-date")
    person = performer(studio)
    today = Calendar.local_date(DateTime.utc_now(), studio.branch)
    yesterday = Date.add(today, -1)
    conn = staff_conn(studio.owner, "template-past@example.test")
    {:ok, view, _} = live(conn, work_schedule_path(studio, today))

    editor_action(view, person, yesterday, "add_day")
    refute has_element?(view, "#staff-schedule-dialog")

    assert has_element?(
             view,
             "#schedule-day-editor-actions",
             "Прошедшие даты доступны только для просмотра."
           )

    editor_action(view, person, Date.beginning_of_month(yesterday), "add")

    assert has_element?(
             view,
             "#staff-plan-calendar-picker calendar-multi[min='#{today}'][focused-date='#{today}']"
           )

    view
    |> element("#staff-plan-calendar-picker")
    |> render_hook("plan_calendar_dates", %{"dates" => "#{yesterday} #{today}"})

    refute has_element?(view, "#staff-schedule-dialog [data-date='#{yesterday}']")
    refute has_element?(view, "#staff-schedule-dialog [data-date='#{today}']")

    next_month = Date.shift(Date.beginning_of_month(today), month: 1)

    view
    |> element("#staff-plan-calendar-picker")
    |> render_hook("plan_calendar_month", %{"date" => "#{next_month}"})

    view
    |> element("#staff-plan-calendar-picker")
    |> render_hook("plan_calendar_dates", %{"dates" => "#{today} #{next_month}"})

    assert has_element?(view, "#staff-plan-date-#{today}")
    assert has_element?(view, "#staff-plan-date-#{next_month}")

    view |> element("#staff-plan-date-#{today}") |> render_click()
    assert has_element?(view, "#staff-plan-calendar-picker[data-dates='#{next_month}']")

    view
    |> form("#staff-schedule-dialog form", %{"plan" => %{"pattern" => "weekly"}})
    |> render_change()

    assert has_element?(view, "#staff-schedule-dialog time[datetime='#{today}']")

    assert {:error, :past_workday} =
             Scheduling.apply_workday_plan(
               studio.owner.id,
               studio.org.id,
               studio.branch.id,
               person.id,
               [{yesterday, :closed}],
               [],
               [],
               expected_rules: [],
               replace: true
             )

    assert {:ok, []} =
             Scheduling.list_rules(studio.owner.id, studio.org.id, studio.branch.id, person.id)
  end

  test "the grid excludes linked breaks from its fields and keeps them when closing dates" do
    capture_workplace_mail()
    studio = studio("plan-linked-break")
    person = performer(studio)
    day = Date.add(studio.day, 1)
    shift(studio, person)
    shift(studio, person, %{weekday: Date.day_of_week(day)})

    assert {:ok, _} =
             Organizations.set_blocks(studio.operator.id, studio.org.id, [:group_classes])

    assert {:ok, _} =
             Catalog.update_service(studio.owner.id, studio.org.id, studio.service.id, %{
               service_type: "group",
               capacity: 6
             })

    assert {:ok, [series]} =
             Groups.create(
               studio.owner.id,
               studio.org.id,
               studio.branch.id,
               studio.service.id,
               %{
                 name: "Пилатес",
                 sessions: [
                   %{
                     starts_at: moment(studio, ~T[10:00:00]),
                     performer_id: person.id,
                     capacity: 4
                   }
                 ],
                 breaks: [
                   %{performer_id: person.id, day: day, start: ~T[11:00:00], end: ~T[11:30:00]}
                 ]
               },
               "plan-linked-break"
             )

    conn = staff_conn(studio.owner, "template-linked-break@example.test")
    {:ok, view, _} = live(conn, work_schedule_path(studio, day))
    view |> element("#schedule-cell-#{person.id}-#{day}") |> render_click()
    refute has_element?(view, "#staff-schedule-dialog input[name^='breaks[']")
    view |> element("#staff-schedule-dialog button[aria-label='Закрыть']") |> render_click()

    editor_action(view, person, day, "remove")

    view
    |> element("#staff-plan-calendar-picker")
    |> render_hook("plan_calendar_dates", %{"dates" => "#{day}"})

    assert has_element?(view, "#staff-schedule-dialog .staff-plan-chip[data-date='#{day}']")

    assert has_element?(
             view,
             "#staff-schedule-dialog .staff-plan-section.is-selected",
             "Выходной"
           )

    assert has_element?(view, "#staff-schedule-dialog button[disabled]", "Сохранить")

    view
    |> form("#staff-schedule-dialog form", %{"plan" => %{"replace" => "true"}})
    |> render_submit()

    refute has_element?(view, "#staff-schedule-dialog")

    assert {:ok, rules} =
             Scheduling.list_rules(studio.owner.id, studio.org.id, studio.branch.id, person.id)

    assert [%{kind: :break, starts_at: ~T[11:00:00], class_series_id: ^series}] =
             Enum.filter(rules, &(&1.kind == :break))

    assert Enum.any?(rules, &(&1.kind == :closed && &1.day == day))
  end

  defp editor_action(view, person, day, mode) do
    view
    |> with_target("#schedule-day-editor-actions")
    |> render_click("open", %{
      "person" => to_string(person.id),
      "mode" => mode,
      "day" => to_string(day),
      "trigger" => "staff-more-#{person.id}"
    })
  end

  defp work_schedule_path(studio, date) do
    "/panel/companies/#{studio.org.id}/locations/#{studio.branch.id}/work-schedule?view=week&date=#{date}"
  end
end

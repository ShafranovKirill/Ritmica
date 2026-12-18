defmodule Ritmica.ReportsPayrollWorkplaceTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2, work_conn: 3]

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "personal statistics use the signed-in employee and never include a colleague's visits" do
    alias Ritmica.{Bookings, Catalog, Identity, Organizations, Payments}
    alias Ritmica.Reports.Staff
    alias RitmicaWeb.ReportsLive

    s = studio("personal-stats")
    org = s.org.id
    branch = s.branch.id

    assert {:ok, _} =
             Organizations.set_blocks(s.operator.id, org, [:payments, :reports_and_payroll])

    anna = account("Anna")
    boris = account("Boris")
    grant(s.owner, s.org, anna, :performer, [s.branch])
    grant(s.owner, s.org, boris, :performer, [s.branch])
    person = performer(s, "Анна")
    colleague = performer(s, "Борис")
    shift(s, person)
    shift(s, colleague)

    assert {:ok, _} = Catalog.link_performer_account(s.owner.id, org, person.id, anna.id)
    assert {:ok, _} = Catalog.link_performer_account(s.owner.id, org, colleague.id, boris.id)

    assert {:ok, booking_ids} =
             Bookings.book(s.owner.id, org, "staff-stats-visits", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), person),
               selection(s, moment(s, ~T[11:00:00]), colleague),
               selection(s, moment(s, ~T[12:00:00]), colleague)
             ])

    assert {:ok, _} = Payments.charge(s.owner.id, org, "mixed-staff-payment", booking_ids, :cash)

    assert {:ok,
            %{
              performer_id: id,
              visits: %{confirmed: 1},
              revenue: %{"RUB" => %{net_minor: 150_000}}
            }} =
             Staff.personal(anna.id, org, branch, s.day, s.day)

    assert id == person.id

    assert {:ok, %{visits: %{confirmed: 2}, revenue: %{"RUB" => %{net_minor: 300_000}}}} =
             Staff.personal(boris.id, org, branch, s.day, s.day)

    other = add_branch(s)
    assert {:error, _} = Staff.personal(anna.id, org, other.id, s.day, s.day)

    conn = staff_conn(anna, "anna-stats@example.test")
    params = %{"starts_on" => s.day, "ends_on" => s.day, "performer" => colleague.id}
    path = ReportsLive.path(org, :personal_stats, branch, params)
    assert {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#personal-statistics .report-metric:first-child strong", "1")
    assert has_element?(view, "#work-sidebar-nav a", "Моя статистика")
    refute has_element?(view, "#report-filters-performer")
    refute render(view) =~ colleague.name
    assert {:ok, _, html} = live(conn, ReportsLive.path(org, :staff_analytics, branch))
    assert html =~ "Раздел или филиал недоступен"

    unlinked = account("Unlinked")
    grant(s.owner, s.org, unlinked, :performer, [s.branch])
    assert {:ok, _, html} = live(staff_conn(unlinked, "unlinked-stats@example.test"), path)
    assert html =~ "привязать ваш аккаунт к карточке сотрудника"

    assert {:ok, :performer} =
             Identity.update_role(
               s.org.created_by_id,
               org,
               :performer,
               %{"personal_stats" => false},
               :any
             )

    refute has_element?(view, "#personal-statistics")
    assert has_element?(view, "[role=alert]", "Раздел или филиал недоступен")
    assert {:error, :forbidden} = Staff.personal(anna.id, org, branch, s.day, s.day)
    assert {:ok, _, html} = live(conn, path)
    assert html =~ "Раздел или филиал недоступен"
  end

  test "changing an administrator to own scope clears their open branch report" do
    alias Ritmica.{Catalog, Identity, Organizations}
    alias RitmicaWeb.ReportsLive

    s = studio("personal-stats-switch")
    org = s.org.id
    branch = s.branch.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:reports_and_payroll])

    admin = account("Administrator and trainer")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    person = performer(s)
    {:ok, _} = Catalog.link_performer_account(s.owner.id, org, person.id, admin.id)

    conn = staff_conn(admin, "reports-switch@example.test")
    assert {:ok, view, _} = live(conn, ReportsLive.path(org, :branch_report, branch))
    assert has_element?(view, "#report-results")

    policy = %{"data_scope" => "own", "personal_stats" => true, "journal" => false}
    assert {:ok, :admin} = Identity.update_role(s.org.created_by_id, org, :admin, policy, :any)
    refute has_element?(view, "#report-results")
    assert has_element?(view, "[role=alert]", "Раздел или филиал недоступен")

    assert {:ok, own, _} = live(conn, ReportsLive.path(org, :personal_stats, branch))
    assert has_element?(own, "#personal-statistics")
    refute has_element?(own, "ritmica-calendar")
    refute has_element?(own, "#work-sidebar-nav a[href*='/reports/branch_report']")
    refute has_element?(own, "#work-sidebar-nav a[href*='/day-overview']")
    refute has_element?(own, "#work-sidebar-nav a[href$='/journal']")

    schedule = "/admin/organizations/#{org}/branches/#{branch}/work-schedule"
    assert {:error, {:live_redirect, %{to: ^schedule}}} = live(conn, "/admin")
    assert has_element?(own, "#work-branch-menu a[href='#{schedule}']")

    stats_only = Map.put(policy, "schedule", false)

    assert {:ok, :admin} =
             Identity.update_role(s.org.created_by_id, org, :admin, stats_only, :any)

    personal = ReportsLive.path(org, :personal_stats, branch)
    assert {:error, {:live_redirect, %{to: ^personal}}} = live(conn, "/admin")
    assert has_element?(own, "#work-branch-menu a[href='#{personal}']")

    no_sections = Map.merge(stats_only, %{"personal_stats" => false, "customers" => false})

    assert {:ok, :admin} =
             Identity.update_role(s.org.created_by_id, org, :admin, no_sections, :any)

    picker = "/admin/organizations/#{org}"
    assert {:error, {:live_redirect, %{to: ^picker}}} = live(conn, "/admin")
    assert {:error, {:live_redirect, %{to: ^picker}}} = live(conn, "#{picker}/network")
    assert {:ok, _, html} = live(conn, picker)
    assert html =~ "Для вашей роли не открыт ни один рабочий раздел"
  end

  test "reports reconcile closed visits and refunds and payroll preserves reviewed revisions" do
    alias Ritmica.{Bookings, Organizations, Payroll, Payments, Reports}
    alias RitmicaWeb.ReportsLive

    s = studio("reports-workplace")
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id
    day = Date.to_iso8601(s.day)
    period = %{"starts_on" => day, "ends_on" => day}

    assert {:ok, _} =
             Organizations.set_blocks(s.operator.id, org, [:payments, :reports_and_payroll])

    trainer = performer(s, "Тренер")
    shift(s, trainer)

    assert {:ok, other} =
             Organizations.create_branch(actor, org, %{
               name: "Восточный филиал",
               time_zone: "Asia/Kamchatka"
             })

    other_trainer = performer(s, "Другой тренер", other)
    shift(s, other_trainer, %{starts_at: ~T[08:00:00], ends_at: ~T[10:00:00]}, other)

    assert {:ok, [completed, cancelled]} =
             Bookings.book(actor, org, "reports-visits", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer),
               selection(s, moment(s, ~T[11:00:00]), trainer)
             ])

    assert {:ok, _} = Payments.charge(actor, org, "reports-cash", [completed, cancelled], :cash)
    # Mark the paid visit closed in the fixture while keeping its original report cohort and slot.
    Ritmica.Repo.get!(Ritmica.Scheduling.Booking, completed)
    |> Ecto.Changeset.change(status: :completed)
    |> Ritmica.Repo.update!()

    assert {:ok, _} = Bookings.cancel(actor, org, "reports-cancel", cancelled, "cancelled")

    conn = staff_conn(s.owner, "reports-owner@example.test")
    assert {:ok, report, _} = live(conn, ReportsLive.path(org, :branch_report, branch, period))
    branch_path = ReportsLive.path(org, :branch_report, branch, period)
    network_path = ReportsLive.path(org, :network_report, branch, period)
    payroll_path = ReportsLive.path(org, :payroll_calculation, branch)
    day_path = RitmicaWeb.DayOverviewLive.path(org, branch)
    branch_analytics = ~s(#work-sidebar-nav .work-nav-disclosure[aria-label="Аналитика"])

    assert has_element?(
             report,
             branch_analytics <> ~s( .work-nav-children > a:first-child[href="#{day_path}"]),
             "Обзор дня"
           )

    assert has_element?(
             report,
             ~s|#work-sidebar-nav .work-nav-disclosure[aria-label="Аналитика"] a[href="#{branch_path}"]|
           )

    refute has_element?(
             report,
             ~s|#work-sidebar-nav .work-nav-disclosure[aria-label="Расчёт зарплат"] a[href="#{payroll_path}"]|
           )

    assert has_element?(
             report,
             ~s(#work-sidebar-nav details[open] + div a[aria-current="page"]),
             "Отчёт по филиалу"
           )

    refute has_element?(report, ~s(main nav[aria-label="Аналитика"]))
    refute render(report) =~ "Отчёты и зарплаты"

    refute has_element?(report, "#report-filters [data-field-name=branch]")
    assert has_element?(report, "#report-services tbody tr")
    assert render(element(report, "#report-revenue tbody")) =~ "3 000 ₽"
    assert render(element(report, "#report-revenue tbody")) =~ "1 500 ₽"
    assert render(element(report, ".report-metrics")) =~ "8,3 %"
    assert has_element?(report, ".report-breakdown div", "Завершённые")

    detail_path =
      ReportsLive.path(org, :branch_report, branch, Map.put(period, "detail", "revenue"))

    render_click(element(report, ".report-metrics a", "Выручка"))
    assert_patch(report, detail_path)
    assert has_element?(report, "#report-visit-details tbody tr", "№#{completed}")
    assert has_element?(report, "#report-visit-details tbody tr", "№#{cancelled}")
    refute has_element?(report, "#report-trend")
    render_click(element(report, "#analytics-detail a", "Вернуться к показателям"))
    assert_patch(report, branch_path)
    assert has_element?(report, "#report-trend")

    assert has_element?(
             report,
             ~s(#work-sidebar-nav .work-nav-children a[href="#{network_path}"])
           )

    render_click(element(report, "#work-sidebar-nav .work-nav-children a", "Сводная аналитика"))
    assert_redirect(report, network_path)
    assert {:ok, overview, _} = live(conn, network_path)
    assert has_element?(overview, "#today-dashboard")
    assert has_element?(overview, ~s(#work-sidebar-nav a[href="#{day_path}"]))
    refute has_element?(overview, "#report-period")

    analytics_path = ReportsLive.path(org, :network_analytics, branch, period)
    assert {:ok, network, _} = live(conn, analytics_path)
    assert has_element?(network, "#report-period label[for=report-period-trigger]", "Период")

    assert has_element?(
             network,
             "#report-period [data-period-value]",
             Calendar.strftime(s.day, "%d.%m.%Y")
           )

    for label <- ["Сегодня", "Вчера", "Неделя", "Месяц"] do
      assert has_element?(network, "#report-period button[data-period-from]", label)
    end

    assert has_element?(network, "#report-period [data-period-custom-toggle]", "За период")
    refute render(network) =~ "Период считается по местному времени каждого филиала."
    refute has_element?(network, "#report-results > .report-heading")
    refute has_element?(network, "#report-comparison-period")

    assert has_element?(
             network,
             ~s(#report-filters [role=option][aria-selected=true][data-filter-select-option="Все филиалы"] input[name="branches[]"][value="all"][checked])
           )

    assert has_element?(
             network,
             ~s(#report-filters input[type=date][name=starts_on][value="#{day}"])
           )

    assert has_element?(
             network,
             ~s(#report-filters input[type=date][name=ends_on][value="#{day}"])
           )

    assert render(element(network, "#report-network tfoot")) =~ "7,1 %"
    assert render(element(network, "#report-branch-#{other.id}")) =~ "0 %"
    assert render(element(network, "#report-branch-#{other.id}")) =~ "Нет данных"
    render_submit(network, "filters", Map.put(period, "branches", [to_string(branch)]))
    refute has_element?(network, "#report-branch-#{other.id}")
    assert render(element(network, "#report-network tfoot")) =~ "8,3 %"
    subset = Map.put(period, "branches", [to_string(branch)])
    assert_patch(network, ReportsLive.path(org, :network_analytics, branch, subset))

    assert {:ok, reloaded, _} =
             live(conn, ReportsLive.path(org, :network_analytics, branch, subset))

    assert has_element?(
             reloaded,
             ~s(#report-filters [role=option][aria-selected=true] input[name="branches[]"][value="#{branch}"][checked])
           )

    refute has_element?(reloaded, "#report-branch-#{other.id}")

    assert has_element?(reloaded, ~s(#work-sidebar-nav a[aria-current=page]), "Сводная аналитика")

    assert has_element?(
             reloaded,
             ~s(#work-branch-menu a[href="/admin/organizations/#{org}/branches/#{other.id}/journal"])
           )

    legacy =
      "/admin/organizations/#{org}/reports/network_report?" <> Plug.Conn.Query.encode(subset)

    assert {:ok, alias_view, _} = live(conn, legacy)
    assert has_element?(alias_view, "#today-dashboard")
    refute has_element?(alias_view, "#report-period")

    assert render_submit(network, "filters", period) =~ "Выберите хотя бы один доступный филиал"
    assert has_element?(network, "#report-network tfoot", "8,3 %")

    render_submit(network, "filters", Map.put(period, "branches", ["all"]))
    assert_patch(network, analytics_path)
    assert has_element?(network, "#report-branch-#{other.id}")

    assert {:error, :not_found} =
             Reports.network(actor, org, s.day, s.day, [branch, other.id + 100_000])

    other_studio = %{s | branch: other}
    east_start = moment(other_studio, ~T[09:00:00])
    assert DateTime.to_date(east_start) == Date.add(s.day, -1)

    assert {:ok, [zero_visit]} =
             Bookings.book(actor, org, "reports-zero", s.customer.id, [
               selection(other_studio, east_start, other_trainer)
             ])

    assert {:ok, _} = Payments.charge(actor, org, "reports-zero-charge", [zero_visit], :cash)
    assert {:ok, _} = Bookings.cancel(actor, org, "reports-zero-refund", zero_visit, "cancelled")
    assert {:ok, zero, _} = live(conn, ReportsLive.path(org, :branch_report, other.id, period))
    assert has_element?(zero, ".report-metric strong", "0 ₽")
    assert has_element?(zero, "#report-revenue tbody td", "0 ₽")

    assert {:ok, %{branches: rows, totals: totals}} = Reports.network(actor, org, s.day, s.day)
    assert Enum.find(rows, &(&1.branch_id == other.id)).visits.cancelled == 1
    assert {:ok, both, _} = live(conn, analytics_path)
    assert has_element?(both, "#report-branch-#{other.id} td:nth-child(3)", "1")
    assert totals.visits.cancelled == 2
    assert has_element?(both, "#report-network tfoot td:nth-child(3)", "2")

    staff_path = ReportsLive.path(org, :staff_analytics, branch, period)
    assert {:ok, analytics, _} = live(conn, analytics_path)

    assert has_element?(
             analytics,
             ~s|#work-sidebar-nav .work-nav-disclosure[aria-label="Организация"] details[open] + div a[aria-current="page"]|,
             "Сводная аналитика"
           )

    assert has_element?(analytics, "#report-branch-#{branch}")
    assert has_element?(analytics, "#report-branch-#{other.id}")
    assert has_element?(analytics, "#report-trend")
    render_submit(analytics, "filters", subset)
    assert_patch(analytics, ReportsLive.path(org, :network_analytics, branch, subset))
    refute has_element?(analytics, "#report-branch-#{other.id}")

    assert has_element?(
             analytics,
             ~s(main .admin-tabs a[href="#{ReportsLive.path(org, :staff_analytics, branch, subset)}"]),
             "Сотрудники"
           )

    assert {:ok, staff, _} = live(conn, staff_path)
    assert has_element?(staff, "#report-performer-#{trainer.id}-#{branch}", "1 500 ₽")
    assert has_element?(staff, "#report-performer-#{other_trainer.id}-#{other.id}", other.name)

    staff_filter =
      Map.merge(period, %{
        "branches" => [to_string(branch)],
        "performer" => to_string(trainer.id)
      })

    render_submit(staff, "filters", staff_filter)
    target = ReportsLive.path(org, :staff_analytics, branch, staff_filter)
    assert_patch(staff, target)
    assert {:ok, restored, _} = live(conn, target)
    refute has_element?(restored, "#report-performer-#{other_trainer.id}-#{other.id}")

    assert has_element?(
             restored,
             "#report-filters #report-filters-performer [role=option][aria-selected=true]",
             trainer.name
           )

    foreign = studio("reports-foreign")
    outsider = performer(foreign)
    bad_filter = Map.put(staff_filter, "performer", to_string(outsider.id))

    assert {:ok, denied, _} =
             live(conn, ReportsLive.path(org, :staff_analytics, branch, bad_filter))

    assert has_element?(denied, "[role=alert]", "Раздел или филиал недоступен")
    refute has_element?(denied, "#report-staff")

    for section <- [:payroll_rules, :payroll_calculation, :payroll_history] do
      {:ok, hidden, _} = live(conn, ReportsLive.path(org, section, branch))
      assert has_element?(hidden, "[role=alert]")
      refute has_element?(hidden, "#payroll-add-rule, #payroll-calculation, #payroll-history")
    end

    Application.put_env(:ritmica, :payroll_workspace_enabled, true)
    on_exit(fn -> Application.delete_env(:ritmica, :payroll_workspace_enabled) end)
    assert {:ok, rules, _} = live(conn, ReportsLive.path(org, :payroll_rules, branch))
    render_click(element(rules, "#payroll-add-rule"))

    params = %{
      "name" => "Ставка тренера",
      "starts_on" => day,
      "ends_on" => day,
      "description" => "Сумма за период"
    }

    assert render_submit(form(rules, "#payroll-rule-form", params)) =~ "Ставка тренера"
    assert {:ok, [rule]} = Payroll.rules(actor, org)
    assert {:ok, ^rule} = Payroll.create_rule(actor, org, params)

    assert {:ok, payroll, _} =
             live(conn, ReportsLive.path(org, :payroll_calculation, branch, period))

    refute has_element?(payroll, ~s(main nav[aria-label="Расчёт зарплат"]))
    refute has_element?(payroll, "#work-sidebar-nav .work-nav-children a", "История расчётов")
    refute has_element?(payroll, "option", "Другой тренер")
    render_click(element(payroll, "button[phx-value-kind=bonus]"))
    render_click(element(payroll, "button[phx-value-kind=penalty]"))

    inputs =
      Map.merge(period, %{
        "rule" => to_string(rule.id),
        "performer" => to_string(trainer.id),
        "currency" => "RUB",
        "base" => "5000,05",
        "adjustments" => %{
          "0" => %{"kind" => "bonus", "amount" => "700,10", "reason" => "Подмена"},
          "1" => %{"kind" => "penalty", "amount" => "300,05", "reason" => "Корректировка"}
        }
      })

    assert render_submit(form(payroll, "#payroll-calculation", inputs)) =~ "5 400,10 ₽"
    assert {:ok, []} = Payroll.history(actor, org, branch, s.day, s.day)

    changed = Map.put(inputs, "base", "6000")
    render_change(form(payroll, "#payroll-calculation", changed))
    refute has_element?(payroll, "button[value=record]")

    assert render_submit(payroll, "calculate", Map.put(changed, "action", "record")) =~
             "рассчитайте итог заново"

    assert {:ok, []} = Payroll.history(actor, org, branch, s.day, s.day)

    render_submit(form(payroll, "#payroll-calculation", inputs))
    assert render_submit(payroll, "calculate", Map.put(inputs, "action", "record")) =~ "Ревизия 1"
    assert render_submit(payroll, "calculate", Map.put(inputs, "action", "record")) =~ "Ревизия 1"
    assert {:ok, [revision]} = Payroll.history(actor, org, branch, s.day, s.day)

    render_submit(form(payroll, "#payroll-calculation", changed))

    assert render_submit(payroll, "calculate", Map.put(changed, "action", "record")) =~
             "Ревизия 2"

    render_click(element(payroll, "a", "Открыть историю расчётов"))
    assert has_element?(payroll, "#payroll-history")
    render_click(element(payroll, "#payroll-open-#{revision.id}"))
    assert render(element(payroll, "#payroll-sheet")) =~ "Подмена"
    assert render(element(payroll, "#payroll-sheet")) =~ "Ставка тренера"

    assert {:ok, reopened, _} =
             live(conn, ReportsLive.path(org, :payroll_history, branch, period))

    assert has_element?(reopened, "#payroll-open-#{revision.id}")
    render_click(element(reopened, "#payroll-open-#{revision.id}"))
    assert render(element(reopened, "#payroll-sheet")) =~ "5 400,10 ₽"

    admin = account("Reports administrator")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    admin_conn = staff_conn(admin, "reports-admin@example.test")

    assert {:ok, admin_report, html} =
             live(admin_conn, ReportsLive.path(org, :branch_report, branch, period))

    assert html =~ "Отчёт по филиалу"
    refute html =~ "История расчётов"

    assert has_element?(
             admin_report,
             branch_analytics <> ~s( .work-nav-children a[href="#{branch_path}"])
           )

    assert has_element?(
             admin_report,
             branch_analytics <> ~s( .work-nav-children > a:first-child[href="#{day_path}"])
           )

    refute has_element?(admin_report, ~s(#work-sidebar-nav [aria-label="Расчёт зарплат"]))

    for {section, bid} <- [
          network_report: branch,
          network_analytics: branch,
          staff_analytics: branch,
          payroll_history: branch,
          branch_report: other.id
        ] do
      assert {:ok, _, denied} = live(admin_conn, ReportsLive.path(org, section, bid, period))
      assert denied =~ "Раздел или филиал недоступен"
    end

    executor = account("Reports executor")
    grant(s.owner, s.org, executor, :performer, [s.branch])
    executor_conn = staff_conn(executor, "reports-executor@example.test")

    assert {:ok, _, denied} =
             live(executor_conn, ReportsLive.path(org, :branch_report, branch, period))

    assert denied =~ "Раздел или филиал недоступен"
    operator_conn = work_conn(s.operator, "reports-operator@example.test", "operator")

    assert {:error, {:redirect, %{to: "/admin/sign-in"}}} =
             live(operator_conn, ReportsLive.path(org, :branch_report, branch, period))

    assert {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:payments])
    assert {:ok, _, disabled} = live(conn, branch_path)
    assert disabled =~ "Раздел или филиал недоступен"

    journal = "/admin/organizations/#{org}/branches/#{branch}/journal"
    assert {:ok, disabled_journal, _} = live(conn, journal)

    assert has_element?(
             disabled_journal,
             branch_analytics <> ~s( .work-nav-children > a:only-child[href="#{day_path}"])
           )

    refute has_element?(disabled_journal, ~s(#work-sidebar-nav [aria-label="Расчёт зарплат"]))
  end
end

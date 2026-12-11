defmodule Ritmica.WorkScheduleTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Mail, Workplace}

  @endpoint RitmicaWeb.Endpoint

  defmodule Adapter do
    def deliver(envelope) do
      send(self(), {:work_mail, envelope})
      {:accepted, "schedule-test"}
    end
  end

  setup do
    previous = Application.get_env(:ritmica, :mail_adapter)
    Application.put_env(:ritmica, :mail_adapter, Adapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :mail_adapter, previous),
        else: Application.delete_env(:ritmica, :mail_adapter)
    end)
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
      "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/work-schedule?date=#{s.day}&view=week"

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

    {:ok, roles, _} = live(owner_conn, "/admin/organizations/#{s.org.id}/network/team/roles")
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

  test "monthly work schedule shows actual shifts and filters employees" do
    studio = studio("work-schedule-page")
    trainer = performer(studio, "График Тренер")
    other = performer(studio, "Второй Тренер")
    shift(studio, trainer)
    conn = staff_conn(studio.owner)
    month = Calendar.strftime(studio.day, "%Y-%m")
    base = "/admin/organizations/#{studio.org.id}/branches/#{studio.branch.id}/work-schedule"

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

  test "one month, today and day editing use the selected branch and keep the schedule open" do
    studio = studio("schedule-grid-editor")
    person = performer(studio, "Сотрудник")
    conn = staff_conn(studio.owner)
    path = "/admin/organizations/#{studio.org.id}/branches/#{studio.branch.id}/work-schedule"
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

  test "own scope restricts the schedule and enforces separate write permission" do
    s = studio("own-work-schedule")
    mine = performer(s, "Своя карточка")
    peer = performer(s, "Коллега")
    actor = account()
    grant(s.owner, s.org, actor, :admin, [s.branch])
    {:ok, _} = Ritmica.Catalog.link_performer_account(s.owner.id, s.org.id, mine.id, actor.id)
    scope = %{"data_scope" => "own", "catalog" => false, "edit_schedule" => true}
    conn = staff_conn(actor)
    base = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}"
    path = base <> "/work-schedule?date=#{s.day}&view=week"
    {:ok, view, _} = live(conn, path)
    view |> element("#schedule-cell-#{peer.id}-#{s.day}") |> render_click()
    assert has_element?(view, "#staff-schedule-dialog")

    {:ok, journal, _} = live(conn, base <> "/journal?new=1&staff_id=#{peer.id}")

    journal
    |> form("#new-journal-entry-form", entry: %{name: "Черновик коллеги"})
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
    job = List.last(all_enqueued(worker: Mail.Worker))
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{text: body}}
    [code] = Regex.run(~r/\b\d{6}\b/, body)
    assert {:ok, token} = Workplace.verify("staff", browser, challenge, code)

    Plug.Test.init_test_session(build_conn(), %{
      "workplace_staff" => token,
      "workplace_browser" => browser
    })
  end
end

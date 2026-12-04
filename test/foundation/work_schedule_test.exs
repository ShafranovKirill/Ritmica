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

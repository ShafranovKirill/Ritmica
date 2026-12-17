defmodule Ritmica.WorkdayPlanBatchTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest, only: [get: 2]
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures

  alias Ritmica.{Bookings, Scheduling}

  @endpoint RitmicaWeb.Endpoint

  test "an occupied time rolls back the plan for every employee and identifies the conflict" do
    s = studio("batch-occupied-workday")
    first = performer(s, "Анна")
    second = performer(s, "Борис")
    first_rule = shift(s, first)
    second_rule = shift(s, second)
    date = s.day
    tomorrow = Date.add(date, 1)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "batch-occupied", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), second)
             ])

    expected = %{first.id => [first_rule], second.id => [second_rule]}
    changes = [{tomorrow, :working}, {date, :closed}]

    assert {:error, {:performer_plan, second_id, ^date, :workday_conflict}} =
             apply_plan(s, expected, changes, true)

    assert second_id == second.id
    assert {:ok, [^first_rule]} = list_rules(s, first)
    assert {:ok, [^second_rule]} = list_rules(s, second)
  end

  test "the editor confirms a replacement and applies one plan to all selected employees" do
    capture_workplace_mail()
    s = studio("batch-plan-editor")
    first = performer(s, "Анна")
    second = performer(s, "Борис")
    original = shift(s, second)
    path = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/work-schedule?date=#{s.day}"
    conn = staff_conn(s.owner, "batch-plan-editor@example.test")
    {:ok, view, _} = live(conn, path)

    view |> element("#schedule-cell-#{first.id}-#{s.day}") |> render_click()
    refute has_element?(view, "input[name='plan[replace]'][type=checkbox]")

    select_second = "#staff-plan-available [phx-value-id='#{second.id}']"
    view |> element(select_second) |> render_click()
    assert has_element?(view, "#staff-schedule-dialog [aria-label='Убрать сотрудника Борис']")
    assert has_element?(view, "#staff-schedule-dialog button[disabled]", "Сохранить")

    view
    |> form("#staff-schedule-dialog form", %{"plan" => %{"replace" => "true"}})
    |> render_change()

    assert has_element?(view, "input[name='plan[replace]'][type=checkbox][checked]")
    view |> element(select_second) |> render_click()
    view |> element(select_second) |> render_click()
    refute has_element?(view, "input[name='plan[replace]'][type=checkbox][checked]")

    view
    |> form("#staff-schedule-dialog form", %{
      "shifts" => %{"0" => %{"from" => "11:00", "to" => "16:00"}}
    })
    |> render_submit()

    date_label = Calendar.strftime(s.day, "%d.%m.%Y")
    assert has_element?(view, "#staff-schedule-dialog [role=alert]", "Борис, #{date_label}")
    assert {:ok, []} = list_rules(s, first)

    view
    |> form("#staff-schedule-dialog form", %{
      "plan" => %{"replace" => "true"},
      "shifts" => %{"0" => %{"from" => "11:00", "to" => "16:00"}}
    })
    |> render_submit()

    refute has_element?(view, "#staff-schedule-dialog")
    date = s.day

    assert {:ok, [%{day: ^date, starts_at: ~T[11:00:00], ends_at: ~T[16:00:00]}]} =
             list_rules(s, first)

    assert {:ok, [^original, %{day: ^date, starts_at: ~T[11:00:00], ends_at: ~T[16:00:00]}]} =
             list_rules(s, second)
  end

  test "a changed day is reported even when the previous day is selected first" do
    s = studio("batch-changed-plan-date")
    first = performer(s, "Анна")
    second = performer(s, "Борис")
    tomorrow = Date.add(s.day, 1)
    changed = rule(s, second, %{day: tomorrow, kind: :closed})
    expected = %{first.id => [], second.id => []}

    for changes <- [[{s.day, :working}, {tomorrow, :working}], [{s.day, :working}]] do
      assert {:error, {:performer_plan, second_id, ^tomorrow, :workday_conflict}} =
               apply_plan(s, expected, changes, true)

      assert second_id == second.id
      assert {:ok, []} = list_rules(s, first)
      assert {:ok, [^changed]} = list_rules(s, second)
    end
  end

  test "reselecting the original employee does not discard the editor's rule snapshot" do
    capture_workplace_mail()
    s = studio("batch-reselected-employee")
    person = performer(s, "Анна")
    date = s.day

    original =
      rule(s, person, %{day: date, kind: :shift, starts_at: ~T[09:00:00], ends_at: ~T[17:00:00]})

    path = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/work-schedule?date=#{date}"
    conn = staff_conn(s.owner, "batch-reselected-employee@example.test")
    {:ok, view, _} = live(conn, path)

    view |> element("#schedule-cell-#{person.id}-#{date}") |> render_click()

    view
    |> element("#staff-schedule-dialog [aria-label='Убрать сотрудника Анна']")
    |> render_click()

    assert {:ok, updated} =
             Scheduling.save_rule(
               s.owner.id,
               s.org.id,
               s.branch.id,
               person.id,
               %{starts_at: ~T[12:00:00]},
               original.id
             )

    view |> element("#staff-plan-available [phx-value-id='#{person.id}']") |> render_click()

    view
    |> form("#staff-schedule-dialog form", %{
      "shifts" => %{"0" => %{"from" => "09:00", "to" => "16:00"}}
    })
    |> render_submit()

    assert has_element?(view, "#staff-schedule-dialog [role=alert]", "График изменился")
    assert {:ok, [^updated]} = list_rules(s, person)
  end

  defp apply_plan(s, expected, changes, replace?) do
    Scheduling.apply_workday_plans(
      s.owner.id,
      s.org.id,
      s.branch.id,
      expected,
      changes,
      [{~T[11:00:00], ~T[16:00:00]}],
      [],
      replace: replace?
    )
  end

  defp list_rules(s, person),
    do: Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, person.id)
end

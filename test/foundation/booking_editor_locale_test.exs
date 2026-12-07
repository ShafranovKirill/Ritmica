defmodule Ritmica.BookingEditorLocaleTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [staff_conn: 2, capture_workplace_mail: 0]
  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  test "the English editor localizes appointment statuses, durations, panels and recurrence" do
    s = studio("editor-locale")
    shift(s, performer(s))
    path = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal?new=1&day=#{s.day}"

    conn =
      s.owner
      |> staff_conn("editor-locale@example.test")
      |> post("/admin/language", %{"locale" => "en", "return_to" => path})
      |> recycle()

    assert {:ok, view, _} = live(conn, path)
    assert has_element?(view, "button[phx-value-status=arrived]", "Arrived")
    assert has_element?(view, "[role=option][data-value='70']", "1 h 10 min")
    assert has_element?(view, "button[phx-value-panel=advanced]", "Advanced fields")
    view |> element("button[phx-value-panel=series]") |> render_click()
    assert has_element?(view, ".appointment-panel-heading", "Recurring appointment")
    assert has_element?(view, "[role=option][data-value=none]", "Without a client")
    view |> element("button[phx-value-panel=notifications]") |> render_click()
    assert has_element?(view, ".appointment-panel-heading", "Appointment notifications")
    assert has_element?(view, ".work-hint", "consent for notifications")
  end
end

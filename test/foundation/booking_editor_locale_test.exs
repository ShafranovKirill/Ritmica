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
    assert has_element?(view, "fieldset.appointment-series[disabled]")

    view
    |> form("#new-journal-entry-form", entry: %{series_enabled: "true"})
    |> render_change()

    refute has_element?(view, "fieldset.appointment-series[disabled]")
    refute has_element?(view, "fieldset.appointment-series [role=option][data-value=none]")
    refute has_element?(view, ".appointment-weekdays")

    view
    |> form("#new-journal-entry-form", entry: %{series_frequency: "week"})
    |> render_change()

    assert has_element?(view, "[role=option][data-value=week]", "Weekly")
    assert has_element?(view, "#booking-series-weekday-label", "Days of the week")

    for {label, day} <- Enum.with_index(~w(Mon Tue Wed Thu Fri Sat Sun), 1) do
      assert has_element?(view, ".appointment-weekdays button[phx-value-day='#{day}']", label)
    end

    assert has_element?(
             view,
             ".appointment-series-preview",
             "Additional appointments with this client: 1"
           )

    view |> element("button[phx-value-panel=notifications]") |> render_click()
    assert has_element?(view, ".appointment-panel-heading", "Appointment notifications")
    assert has_element?(view, ".work-hint", "consent for notifications")
  end
end

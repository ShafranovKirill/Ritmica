defmodule Ritmica.StaffPersonnelLiveTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures
  import Ritmica.SchedulingFixtures
  @endpoint RitmicaWeb.Endpoint

  setup do
    capture_workplace_mail()
  end

  test "only an owner can open the private form, save it and see the values after reload" do
    s = studio()
    person = performer(s)
    conn = staff_conn(s.owner, "owner-personnel@example.test")

    url =
      "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/staff/#{person.id}?tab=personnel"

    {:ok, view, _} = live(conn, url)
    view |> element(".staff-section-heading button", "Изменить") |> render_click()
    assert has_element?(view, "input[name='personnel[permit_expires_on]']")

    view
    |> form("form[phx-submit=save]",
      personnel: %{
        first_name: "Елена",
        last_name: "Кукушкина",
        hired_on: "2025-01-03",
        passport: "Тестовый документ"
      }
    )
    |> render_submit()

    assert has_element?(view, "dd", "03.01.2025")
    assert {:ok, _, html} = live(conn, url)
    assert html =~ "Тестовый документ"
    admin = account("Administrator")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    {:ok, _, admin_html} = live(staff_conn(admin, "admin-personnel@example.test"), url)
    refute admin_html =~ "Тестовый документ"
    refute admin_html =~ "Паспортные данные"
    refute admin_html =~ "Доп. информация"
  end
end

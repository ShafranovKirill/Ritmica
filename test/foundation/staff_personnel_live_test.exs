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

  test "revoking an owner's membership prevents saving and reopening a private record" do
    s = provisioned_studio("personnel-revoked-studio")
    person = performer(s)
    former_owner = account("Second owner")
    grant(s.owner, s.org, former_owner, :owner)
    owner_conn = staff_conn(s.owner, "personnel-main-owner@example.test")
    conn = staff_conn(former_owner, "personnel-revoked-owner@example.test")

    url =
      "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/staff/#{person.id}?tab=personnel"

    {:ok, owner, _} = live(owner_conn, url)
    owner |> element(".staff-section-heading button", "Изменить") |> render_click()

    owner
    |> form("form[phx-submit=save]", personnel: %{passport: "Вымышленный документ 101"})
    |> render_submit()

    assert has_element?(owner, "dd", "Вымышленный документ 101")

    {:ok, view, _} = live(conn, url)
    view |> element(".staff-section-heading button", "Изменить") |> render_click()
    assert has_element?(view, "#personnel-passport", "Вымышленный документ 101")

    # Keep the open form mounted until the outstanding submission is processed.
    :sys.replace_state(view.pid, fn state ->
      Phoenix.PubSub.unsubscribe(Ritmica.PubSub, Ritmica.Workplace.access_topic(former_owner.id))
      state
    end)

    assert {:ok, _} = Ritmica.Identity.revoke_member(s.owner.id, s.org.id, former_owner.id)

    assert {:error, {:live_redirect, %{to: "/admin"}}} =
             view
             |> form("form[phx-submit=save]", personnel: %{passport: "Вымышленная замена 202"})
             |> render_submit()

    assert {:error, {:redirect, %{to: "/admin/sign-in"}}} = live(conn, url)
    html = conn |> get(url) |> html_response(302)
    refute html =~ "Вымышленный документ 101"
    refute html =~ "Вымышленная замена 202"
    refute html =~ "personnel-passport"

    prefix = Ritmica.OrganizationStorage.studio_prefix(s.org.id)

    assert %{passport: "Вымышленный документ 101"} =
             Repo.get_by!(Ritmica.StaffPersonnel, [performer_id: person.id], prefix: prefix)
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

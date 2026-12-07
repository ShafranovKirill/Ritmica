defmodule Ritmica.StaffProfileTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Catalog, Mail, Workplace}

  @endpoint RitmicaWeb.Endpoint
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACAQMAAABIeJ9nAAAAA1BMVEXVsJVImANyAAAADElEQVQI12NgYGAAAAAEAAEnNCcKAAAAAElFTkSuQmCC"
       )

  defmodule Adapter do
    def deliver(envelope) do
      send(self(), {:work_mail, envelope})
      {:accepted, "staff-profile-test"}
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

  test "profile photo and fields persist, while staff lists omit photo data" do
    studio = studio("staff-profile")
    person = performer(studio, "Анна Демо")
    conn = staff_conn(studio.owner, "profile@example.test")
    path = "/admin/organizations/#{studio.org.id}/branches/#{studio.branch.id}/staff/#{person.id}"

    assert {:ok, local, html} = live(conn, path)
    refute html =~ "staff-profile-form"

    assert {:ok, view, html} =
             local
             |> element("a", "Управлять профилем в организации")
             |> render_click()
             |> follow_redirect(conn)

    assert html =~ "Фото сотрудника"

    upload =
      file_input(view, ".staff-profile-form", :photo, [
        %{name: "avatar.png", content: @png, type: "image/png"}
      ])

    render_upload(upload, "avatar.png")

    assert view
           |> form(".staff-profile-form",
             performer: %{name: "Анна Демо", specialization: "Пилатес", position: "Тренер"}
           )
           |> render_submit() =~ "Данные сотрудника сохранены"

    assert {:ok, [listed]} =
             Catalog.branch_performers(studio.owner.id, studio.org.id, studio.branch.id)

    assert listed.photo_data == nil
    assert listed.position == "Тренер"

    assert {:ok, photo} =
             Catalog.performer_photo(studio.owner.id, studio.org.id, studio.branch.id, person.id)

    assert String.starts_with?(photo, "data:image/png;base64,")
    assert {:ok, _, reloaded} = live(conn, path)
    assert reloaded =~ "data:image/png;base64,"

    assert {:ok, settings, _} =
             live(
               conn,
               "/admin/organizations/#{studio.org.id}/network/team/#{person.id}?tab=settings"
             )

    assert settings
           |> form(".staff-profile-form", performer: %{dismissed: "true", archived: "false"})
           |> render_submit() =~ "Данные сотрудника сохранены"

    assert {:ok, [updated]} =
             Catalog.branch_performers(studio.owner.id, studio.org.id, studio.branch.id)

    assert updated.dismissed
    refute updated.archived
  end

  test "invalid image signature does not update employee" do
    studio = studio("staff-profile-invalid-image")
    person = performer(studio, "Анна Демо")
    conn = staff_conn(studio.owner, "profile-invalid@example.test")
    path = "/admin/organizations/#{studio.org.id}/network/team/#{person.id}"
    assert {:ok, view, _} = live(conn, path)

    upload =
      file_input(view, ".staff-profile-form", :photo, [
        %{name: "avatar.png", content: "invalid-image", type: "image/png"}
      ])

    render_upload(upload, "avatar.png")

    assert view
           |> form(".staff-profile-form", performer: %{name: "Другое имя"})
           |> render_submit() =~ "Файл фотографии повреждён"

    assert {:ok, [listed]} =
             Catalog.branch_performers(studio.owner.id, studio.org.id, studio.branch.id)

    assert listed.name == "Анна Демо"
  end

  test "branch administrator can view assigned employee without owner editing controls" do
    studio = studio("staff-profile-admin")
    person = performer(studio, "Анна Демо")
    admin = account("Administrator")
    grant(studio.owner, studio.org, admin, :admin, [studio.branch])
    conn = staff_conn(admin, "profile-admin@example.test")
    path = "/admin/organizations/#{studio.org.id}/branches/#{studio.branch.id}/staff/#{person.id}"

    assert {:ok, _, html} = live(conn, path)
    assert html =~ "Анна Демо"
    refute html =~ "staff-profile-form"

    assert {:ok, nil} =
             Catalog.performer_photo(admin.id, studio.org.id, studio.branch.id, person.id)
  end

  defp staff_conn(account, email) do
    assert {:ok, _} = Workplace.provision_address(account.id, email)
    browser = Workplace.random_token()
    assert {:ok, challenge} = Workplace.issue(email, "staff", browser, {127, 0, 0, 1})
    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: ^email, text: body}}
    [code] = Regex.run(~r/\b\d{6}\b/, body)
    assert {:ok, token} = Workplace.verify("staff", browser, challenge, code)

    Plug.Test.init_test_session(build_conn(), %{
      "workplace_staff" => token,
      "workplace_browser" => browser
    })
  end
end

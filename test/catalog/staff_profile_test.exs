defmodule Ritmica.StaffProfileTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Catalog, Mail, Workplace}

  @endpoint RitmicaWeb.Endpoint
  setup do: Ritmica.WorkplaceFixtures.capture_workplace_mail()

  test "owner can browse information, assigned services, bookings and schedule" do
    studio = studio("staff-profile")
    person = performer(studio, "Анна Демо")
    shift(studio, person)

    assert {:ok, [booking_id]} =
             Ritmica.Bookings.book(
               studio.owner.id,
               studio.org.id,
               "profile",
               studio.customer.id,
               [
                 selection(studio, moment(studio, ~T[10:00:00]), person)
               ]
             )

    conn = staff_conn(studio.owner, "profile@example.test")

    path =
      "/panel/companies/#{studio.org.id}/network/team/#{person.id}?branch=#{studio.branch.id}"

    assert {:ok, view, _} = live(conn, path)
    assert has_element?(view, "main", studio.branch.name)
    assert has_element?(view, ".staff-section-heading #staff-edit", "Изменить")
    refute has_element?(view, "main form")
    view |> element("header .staff-profile-tabs a", "Услуги") |> render_click()
    assert has_element?(view, ".staff-profile-rows li", studio.service.name)
    refute has_element?(view, "#staff-edit")
    view |> element(".staff-profile-tabs a", "Записи") |> render_click()

    assert has_element?(
             view,
             ".staff-profile-rows a[href*='/visits/#{booking_id}']",
             studio.service.name
           )

    view |> element(".staff-profile-period a", "Прошедшие") |> render_click()
    assert has_element?(view, "[aria-current=page]", "Прошедшие")
    assert has_element?(view, "main", "Записей нет")
    view |> element(".staff-profile-tabs a", "Расписание") |> render_click()
    assert has_element?(view, "main a[href*='staff=#{person.id}']", studio.branch.name)
  end

  test "information editor preserves a legacy biography and saves formatted text in the card" do
    studio = studio("profile-biography")
    public!(studio)
    person = performer(studio)

    {:ok, _} =
      Catalog.update_performer(studio.owner.id, studio.org.id, person.id, %{
        position: "Тренер",
        specialization: "Пилатес",
        public_description: "Прежний текст"
      })

    {:ok, _} = Ritmica.Organizations.set_booking_english(studio.owner.id, studio.org.id, true)
    conn = staff_conn(studio.owner, "profile-bio@example.test")
    path = "/panel/companies/#{studio.org.id}/network/team/#{person.id}"
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, ".staff-extra dd", "Тренер")
    assert has_element?(view, ".staff-extra dd", "Пилатес")
    assert has_element?(view, ".staff-extra dd", "Без доступа")
    view |> element(".staff-section-heading #staff-edit") |> render_click()
    assert has_element?(view, "input[name=public_description][value='Прежний текст']")

    assert has_element?(view, "input[name=booking_visible][checked]")
    assert has_element?(view, "input[name='translations[en][specialization]']")

    document = %{
      type: "doc",
      content: [
        %{
          type: "paragraph",
          content: [
            %{type: "text", text: "Описание сотрудника", marks: [%{type: "bold"}]}
          ]
        }
      ]
    }

    value = "tiptap:" <> Jason.encode!(document)

    view
    |> form("#editor-performer-#{person.id}")
    |> render_submit(%{
      "translations" => %{"en" => %{"specialization" => "Pilates"}},
      "public_description" => value,
      "booking_visible" => "false"
    })

    assert {:ok, reopened, _} = live(conn, path)
    assert has_element?(reopened, ".staff-biography strong", "Описание сотрудника")
    reopened |> element("#staff-edit") |> render_click()
    refute has_element?(reopened, "input[name=booking_visible][checked]")
    assert has_element?(reopened, "input[name='translations[en][specialization]'][value=Pilates]")
    assert has_element?(reopened, "input[name=public_description][value^='tiptap:']")
  end

  test "owner can review dismissed staff and a membership without a performer" do
    studio = studio("archived-profile")
    person = performer(studio)
    conn = staff_conn(studio.owner, "profile-archive@example.test")

    assert {:ok, _} =
             Ritmica.Identity.StaffDismissal.run(
               studio.owner.id,
               studio.org.id,
               {:performer, person.id}
             )

    path = "/panel/companies/#{studio.org.id}/network/team"
    assert {:ok, archived, _} = live(conn, "#{path}/#{person.id}")
    assert has_element?(archived, ".staff-profile-header", "Уволен")
    assert has_element?(archived, ".staff-profile-tabs a", "Записи")
    refute has_element?(archived, ".staff-profile-tabs a", "Расписание")
    member = grant(studio.owner, studio.org, account("Участник"), :admin, [studio.branch])
    assert {:ok, member_view, _} = live(conn, "#{path}/members/#{member.id}")
    assert has_element?(member_view, ".staff-profile-header", "Администратор")
    assert has_element?(member_view, "main", studio.branch.name)

    for {label, index} <-
          Enum.with_index(
            [
              "Имя сотрудника",
              "Должность",
              "Роль в кабинете",
              "Локации",
              "Специализация",
              "Описание для онлайн-записи"
            ],
            1
          ) do
      assert has_element?(member_view, ".staff-extra > div:nth-child(#{index}) dt", label)
    end

    for index <- [2, 5, 6] do
      assert has_element?(member_view, ".staff-extra > div:nth-child(#{index}) dd", "—")
    end

    refute has_element?(member_view, ".staff-profile-tabs a", "Записи")
  end

  test "a standalone login can be assigned a custom performer role and found in the team" do
    studio = studio("custom-role-profile")
    person = performer(studio, "Галина")
    member = grant(studio.owner, studio.org, account("Специалист"), :admin, [studio.branch])
    conn = staff_conn(studio.owner, "assign-role@example.test")
    path = "/panel/companies/#{studio.org.id}/network/team"

    {:ok, settings} = Ritmica.Identity.role_settings(studio.org.created_by_id, studio.org.id)

    {:ok, role} =
      Ritmica.Identity.create_role(
        studio.org.created_by_id,
        studio.org.id,
        "Инструктор",
        :performer,
        %{"journal" => true},
        settings.role_revision
      )

    {:ok, view, _} = live(conn, "#{path}/members/#{member.id}?action=edit")
    editor = "#editor-access-#{member.id}"
    assert has_element?(view, editor <> " [role=option]", "Инструктор")
    render_change(form(view, editor, %{role: role}))
    assert has_element?(view, editor <> " input[name=profile_id]")
    render_change(form(view, editor, %{profile_id: to_string(person.id)}))
    render_submit(form(view, editor))
    assert has_element?(view, ".staff-profile-header", "Инструктор")

    {:ok, team, _} = live(conn, path)
    render_change(form(team, "#team-filters", %{team_role: role}))
    assert has_element?(team, "#team-performer-#{person.id}", "Инструктор")
    assert has_element?(team, "#team-filters input[name=team_role][value='#{role}'][checked]")
    refute has_element?(team, "#team-table td", "Владелец")
  end

  test "branch administrator can view assigned employee without owner editing controls" do
    studio = studio("staff-profile-admin")
    person = performer(studio, "Анна Демо")
    admin = account("Administrator")
    grant(studio.owner, studio.org, admin, :admin, [studio.branch])
    conn = staff_conn(admin, "profile-admin@example.test")
    path = "/panel/companies/#{studio.org.id}/locations/#{studio.branch.id}/staff/#{person.id}"

    assert {:ok, _, html} = live(conn, path)
    assert html =~ "Анна Демо"
    refute html =~ "staff-profile-form"

    assert {:ok, denied, _} =
             live(conn, "/panel/companies/#{studio.org.id}/network/team/#{person.id}")

    assert has_element?(denied, "[role=alert]", "Сотрудник недоступен")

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

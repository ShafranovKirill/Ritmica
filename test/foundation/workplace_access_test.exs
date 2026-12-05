defmodule Ritmica.WorkplaceAccessTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures

  import Ritmica.WorkplaceFixtures,
    only: [capture_workplace_mail: 0, staff_conn: 2, staff_conn: 3, work_conn: 3]

  alias Ritmica.{Identity, Mail, Workplace}

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "work code is bound to the browser and purpose, and logout revokes the token" do
    s = studio("work-account")
    email = "owner@example.test"
    assert {:ok, _} = Workplace.provision_address(s.owner.id, email)
    browser = Workplace.random_token()

    assert {:ok, id} = Workplace.issue(email, "staff", browser, {127, 0, 0, 1})
    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: ^email, text: text}}

    [code] = Regex.run(~r/\b\d{6}\b/, text)
    assert {:error, :invalid_code} = Workplace.verify("staff", Workplace.random_token(), id, code)
    assert {:error, :invalid_code} = Workplace.verify("operator", browser, id, code)
    assert {:ok, token} = Workplace.verify("staff", browser, id, code)
    assert {:error, :invalid_code} = Workplace.verify("staff", browser, id, code)
    assert {:error, :unauthenticated} = Workplace.authenticate(token, "operator")
    assert {:ok, %{account_id: account}} = Workplace.authenticate(token, "staff")
    assert account == s.owner.id
    assert :ok = Workplace.revoke(token)
    assert {:error, :unauthenticated} = Workplace.authenticate(token, "staff")
  end

  test "guest is redirected and an open visit loses access after revocation" do
    studio = studio("work-live")
    trainer = performer(studio)
    shift(studio, trainer)

    assert {:ok, [id]} =
             Ritmica.Bookings.book(studio.owner.id, studio.org.id, "live", studio.customer.id, [
               selection(studio, moment(studio, ~T[10:00:00]), trainer)
             ])

    org = studio.org.id
    path = "/admin/organizations/#{org}/visits/#{id}"
    assert redirected_to(get(build_conn(), path)) == "/admin/sign-in"

    admin = account("Desk")
    grant(studio.owner, studio.org, admin, :admin, [studio.branch])
    assert {:ok, _} = Workplace.provision_address(admin.id, "desk@example.test")
    browser = Workplace.random_token()

    assert {:ok, challenge} =
             Workplace.issue("desk@example.test", "staff", browser, {127, 0, 0, 1})

    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{text: body}}
    [code] = Regex.run(~r/\b\d{6}\b/, body)
    assert {:ok, token} = Workplace.verify("staff", browser, challenge, code)

    conn = Plug.Test.init_test_session(build_conn(), %{"workplace_staff" => token})
    assert {:ok, view, html} = live(conn, path)
    assert html =~ "Комментарий"

    assert view
           |> form("form#visit-comment-#{id}", %{"comment" => "Сохранено в LiveView"})
           |> render_submit() =~ "Комментарий сохранён"

    assert_push_event(view, "visit:saved", %{
      key: first_key,
      next_key: next_key,
      revision: revision
    })

    refute first_key == next_key

    assert render_submit(element(view, "#visit-comment-#{id}"), %{
             "revision" => Integer.to_string(revision),
             "key" => next_key,
             "comment" => "Уточнение"
           }) =~ "Комментарий сохранён"

    assert {:ok, %{comment: "Уточнение", revision: latest}} =
             Ritmica.Scheduling.Visit.get(admin.id, org, id)

    assert latest == revision + 1

    assert {:ok, _} = Identity.revoke_member(studio.owner.id, org, admin.id)
    assert_redirect(view, "/admin/sign-in")
  end

  test "the sidebar keeps authorized destinations and the selected branch across workspaces" do
    alias RitmicaWeb.{GroupsLive, OperationsLive, StudioLive}

    s = studio("shared-navigation")
    branch = add_branch(s, "West")
    assert {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])

    journal = "/admin/organizations/#{s.org.id}/branches/#{branch.id}/journal"
    clients = OperationsLive.path(s.org.id, :clients, branch.id)
    settings = StudioLive.path(s.org.id, "services", branch.id)
    groups = GroupsLive.path(s.org.id, branch.id)
    conn = staff_conn(s.owner, "owner-navigation@example.test")

    for path <- [journal, clients, settings, groups] do
      assert {:ok, view, _} = live(conn, path)

      if path == journal do
        assert has_element?(view, ".journal-profile", s.owner.name)
        assert has_element?(view, ".journal-profile form[action='/admin/sign-out']")
        assert has_element?(view, ".journal-add-person[href*='add_shift=1']")
      else
        refute has_element?(view, ".journal-topline")
      end

      assert has_element?(view, "#work-branch-menu a[href*='add_branch=1']", "Добавить")
      assert has_element?(view, "#work-branch-menu form[action='/admin/sign-out']")
      assert has_element?(view, ".work-branch-trigger", branch.name)
      assert has_element?(view, ".work-sidebar [data-theme-toggle]")
      assert has_element?(view, "#work-sidebar-nav a[aria-current=page][href='#{path}']")

      for href <- [journal, clients, settings, groups] do
        assert has_element?(view, "#work-sidebar-nav a[href='#{href}']")
      end
    end

    user = account("Trainer navigation")
    grant(s.owner, s.org, user, :performer, [branch])
    trainer_conn = staff_conn(user, "trainer-navigation@example.test")
    assert {:ok, view, _} = live(trainer_conn, clients)
    assert has_element?(view, "#work-sidebar-nav a[href='#{journal}']", "Мой график")
    refute has_element?(view, "#work-branch-menu a", s.branch.name)
    refute has_element?(view, "#work-sidebar-nav a[href='#{settings}']")
    refute has_element?(view, "#work-sidebar-nav a[href='#{groups}']")
  end

  test "a performer with one membership goes to their working day" do
    s = studio("single-performer-workplace")
    user = account("Only performer")
    grant(s.owner, s.org, user, :performer, [s.branch])
    conn = staff_conn(user, "only-performer@example.test")

    path = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal"
    assert {:error, {:redirect, %{to: ^path}}} = live(conn, "/admin")
    assert {:ok, view, html} = live(conn, path)
    assert html =~ "Мой график"
    assert html =~ "На этот день визитов нет"
    assert has_element?(view, ".journal-profile", user.name)
    refute has_element?(view, ".journal-add-person")
    refute has_element?(view, ".journal-settings a", "Лист ожидания")
    refute has_element?(view, "nav[aria-label='Вид журнала']")
    refute has_element?(view, "select[name=payment_status]")
  end

  test "an owner opens the journal directly and chooses a branch when another is added" do
    s = studio("owner-entry")
    conn = staff_conn(s.owner, "owner-entry@example.test")
    organization = "/admin/organizations/#{s.org.id}"
    journal = "#{organization}/branches/#{s.branch.id}/journal"

    assert {:error, {:redirect, %{to: ^journal}}} = live(conn, "/admin")

    second = add_branch(s, "Another branch")
    assert {:error, {:redirect, %{to: ^organization}}} = live(conn, "/admin")
    assert {:ok, _, html} = live(conn, organization)
    assert html =~ s.branch.name
    assert html =~ second.name

    business(s.operator, "second-owner-entry", s.owner)
    assert {:ok, _, html} = live(conn, "/admin")
    assert html =~ "second-owner-entry"
    refute html =~ "Токен приглашения"
  end

  test "an invitation shows only its authorized summary and reopens an accepted workplace" do
    s = studio("workplace-invite")
    target = account("Invited desk")
    wrong = account("Another desk")
    grant(s.owner, s.org, wrong, :admin, [s.branch])
    business(s.operator, "existing-workplace", target)

    assert {:ok, %{token: token}} =
             Identity.invite(s.owner.id, s.org.id, target.id, :admin, [s.branch.id])

    guest = get(build_conn(), "/admin/invite", %{"token" => token})
    assert redirected_to(guest) == "/admin"
    assert Plug.Conn.get_session(guest, "workplace_invite") == token
    assert html_response(get(guest, "/admin/sign-in"), 200) =~ "Приглашение"
    assert html_response(get(guest, "/admin/sign-in"), 200) =~ s.branch.name

    wrong_conn = staff_conn(wrong, "other-invite@example.test", %{"workplace_invite" => token})
    assert {:ok, view, html} = live(wrong_conn, "/admin")
    assert html =~ "Сменить аккаунт"

    refute has_element?(
             view,
             "section[aria-label='Рабочее приглашение'] button",
             "Принять приглашение"
           )

    target_conn = staff_conn(target, "invited-desk@example.test", %{"workplace_invite" => token})
    assert {:ok, _, html} = live(target_conn, "/admin")
    assert html =~ "Принять приглашение"
    journal = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal"
    accepted = post(target_conn, "/admin/invitation")
    assert redirected_to(accepted) == journal
    refute Plug.Conn.get_session(accepted, "workplace_invite")
    assert {:ok, _, html} = live(target_conn, "/admin")
    assert html =~ "Открыть кабинет"
    assert redirected_to(post(target_conn, "/admin/invitation")) == journal
  end

  test "operator resumes the contacts wizard and a repeated creation yields one studio" do
    operator = operator()
    conn = work_conn(operator, "operator-stage02@example.test", "operator")
    assert {:ok, view, html} = live(conn, "/operator")
    assert html =~ "Пока нет подключённых организаций"

    assert {:error, {:live_redirect, %{to: draft_url}}} =
             view |> element("button", "Подключить организацию") |> render_click()

    assert {:ok, draft, _} = live(conn, draft_url)

    assert render_submit(draft, "save", %{"revision" => "1", "direction" => "next"}) =~
             "Проверьте это поле"

    contacts = %{
      "revision" => "1",
      "direction" => "next",
      "name" => "Студия на Неве",
      "contact_name" => "Руководитель",
      "email" => "office-stage02@example.test",
      "position" => "Управляющая"
    }

    assert render_submit(draft, "save", contacts) =~ "Получатель приглашения"
    assert {:ok, list, _} = live(conn, "/operator?tab=drafts")
    assert has_element?(list, "a[href='#{draft_url}']", "Продолжить")
    assert {:ok, resumed, html} = live(conn, draft_url)
    assert html =~ "Получатель приглашения"

    assert render_submit(resumed, "save", %{
             "revision" => "2",
             "direction" => "next",
             "owner_name" => "Владелец",
             "owner_email" => "owner-stage02@example.test",
             "branch_name" => "Первый филиал",
             "time_zone" => "Europe/Moscow"
           }) =~ "Создать кабинет"

    request = %{"revision" => "3", "direction" => "finish"}
    assert render_submit(resumed, "save", request) =~ "Кабинет создан"
    assert render_submit(resumed, "save", request) =~ "Кабинет создан"

    assert {:ok, [%{id: org}]} = Ritmica.Organizations.list_for_operator(operator.id)

    assert {:ok, %{position: "Управляющая"}} =
             Ritmica.Organizations.get_onboarding_card(operator.id, org)

    assert {:ok, %{id: invitation, accepted: false}} = Identity.owner_invitation(operator.id, org)

    assert {:ok, access, html} = live(conn, "/operator/organizations/#{org}?tab=access")
    assert html =~ "Ожидает принятия"
    refute html =~ "owner-stage02@example.test"

    assert access |> element("button", "Отправить повторно") |> render_click() =~ "В очереди"
    assert {:ok, %{id: replaced}} = Identity.owner_invitation(operator.id, org)
    assert replaced != invitation
  end
end

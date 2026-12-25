defmodule Ritmica.WorkplaceAccessTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures

  import Ritmica.WorkplaceFixtures,
    only: [capture_workplace_mail: 0, staff_conn: 2, staff_conn: 3, work_conn: 3]

  alias Ritmica.{Identity, Mail, Organizations, Workplace}
  alias Ritmica.Organizations.OwnerSetup

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "switching browser account invalidates the editor and the old token" do
    s = studio("switch-login")
    conn = staff_conn(s.owner, "old-editor@example.test")
    token = Plug.Conn.get_session(conn, "workplace_staff")

    path =
      RitmicaWeb.OperationsNavigation.path(s.org.id, :clients, s.branch.id, %{
        "client" => s.customer.id,
        "tab" => "edit"
      })

    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#customer-editor")
    other = studio("switch-target")
    email = "replacement@example.test"
    password = "temporary password"

    {:ok, _} =
      Identity.create_staff(
        other.owner.id,
        other.org.id,
        email,
        "Desk",
        :admin,
        [other.branch.id],
        password,
        []
      )

    login = post(conn, "/panel/sign-in", %{email: email, password: password})
    assert redirected_to(login) == "/panel/initial-password"
    assert_redirect(view, "/panel/sign-in")
    assert {:error, :unauthenticated} = Workplace.authenticate(token, "staff")
    {:ok, denied, _} = live(recycle(login), path)
    refute has_element?(denied, "#customer-editor")
    refute render(denied) =~ s.customer.phone
  end

  test "branch reassignment clears both tabs and a revoked role cannot replay a saved command" do
    alias Ritmica.Customers
    alias RitmicaWeb.OperationsNavigation
    s = studio("tabs-access")
    second = add_branch(s)
    other = studio("tabs-foreign")
    actor = account("Two roles")
    grant(other.owner, other.org, actor, :admin, [other.branch])
    member = grant(s.owner, s.org, actor, :admin, [s.branch], view_contacts: true)
    conn = staff_conn(actor, "tabs-access@example.test")

    create = fn ->
      Customers.create(actor.id, s.org.id, s.branch.id, %{name: "Saved once"}, "tabs-create")
    end

    assert {:ok, created} = create.()
    assert {:ok, ^created} = create.()

    path =
      OperationsNavigation.path(s.org.id, :clients, s.branch.id, %{
        "client" => s.customer.id,
        "tab" => "edit"
      })

    {:ok, editor, _} = live(conn, path)
    {:ok, list, _} = live(conn, OperationsNavigation.path(s.org.id, :clients, s.branch.id))
    assert has_element?(editor, "#customer-editor")
    assert render(list) =~ created.name
    {:ok, _} = Identity.update_member_access(s.owner.id, s.org.id, member.id, [second.id], %{})
    refute has_element?(editor, "#customer-editor")
    refute render(list) =~ created.name
    assert {:error, _} = create.()
    {:ok, _} = Identity.update_member_access(s.owner.id, s.org.id, member.id, [s.branch.id], %{})
    assert has_element?(editor, "#customer-editor")
    {:ok, _} = Identity.revoke_member(s.owner.id, s.org.id, actor.id)
    refute has_element?(editor, "#customer-editor")
    assert {:error, _} = create.()

    assert {:ok, _} =
             Workplace.authenticate(Plug.Conn.get_session(conn, "workplace_staff"), "staff")

    assert {:ok, _, html} =
             live(conn, OperationsNavigation.path(other.org.id, :clients, other.branch.id))

    refute html =~ created.name
  end

  test "operator sees recalculated obligations when a module disable plan becomes stale" do
    import Ritmica.AdminPaymentFixtures

    {s, store, trainer} = payment_studio("yookassa")
    pending_payment(s, store, trainer, "first-obligation", ~T[10:00:00])
    path = "/admin/companies/#{s.org.id}?tab=blocks"
    conn = work_conn(s.operator, "operator-stale-block-plan@example.test", "operator")
    {:ok, view, _} = live(conn, path)

    view |> form("#toggle-payments") |> render_change(%{"enabled" => "false"})

    assert has_element?(
             view,
             ".operator-block-confirm .module-confirm-summary dt",
             "Платежи"
           )

    assert has_element?(view, ".operator-block-confirm .module-confirm-summary dd", "1")

    pending_payment(s, store, trainer, "second-obligation", ~T[12:00:00])
    view |> element(".operator-block-confirm button", "Отключить") |> render_click()

    assert :payments in Repo.reload!(s.org).enabled_blocks
    assert has_element?(view, "ritmica-toast", "Обязательства изменились.")
    assert has_element?(view, ".operator-block-confirm .module-confirm-summary dd", "2")
    view |> element(".operator-block-confirm button", "Отмена") |> render_click()
    refute has_element?(view, ".operator-block-confirm")
    assert has_element?(view, "#module-payments[checked]")

    {:ok, reopened, _} = live(conn, path)
    assert has_element?(reopened, "#module-payments[checked]")
    assert :payments in Repo.reload!(s.org).enabled_blocks
    reopened |> form("#toggle-payments") |> render_change(%{"enabled" => "false"})

    assert has_element?(
             reopened,
             ".operator-block-confirm .module-confirm-summary dd",
             "2"
           )

    reopened |> element(".operator-block-confirm button", "Отключить") |> render_click()
    refute :payments in Repo.reload!(s.org).enabled_blocks
    {:ok, disabled, _} = live(conn, path)
    assert has_element?(disabled, "#module-payments:not([checked])")
  end

  test "platform visit is limited to one organization and the lifetime of the operator login" do
    s = studio("operator-visit")
    second_branch = add_branch(s)
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [])
    other = studio("outside-visit")
    path = "/admin/companies/#{s.org.id}/enter"
    assert redirected_to(post(build_conn(), path)) == "/admin/sign-in"
    conn = work_conn(s.operator, "visit-operator@example.test", "operator")
    parent = Plug.Conn.get_session(conn, "workplace_operator")
    entered = post(conn, path)
    token = Plug.Conn.get_session(entered, "workplace_staff")

    assert redirected_to(entered) ==
             "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"

    assert {:ok, %{account_id: actor}} = Workplace.authenticate(token, "staff")
    assert {:ok, [%{id: id}]} = Organizations.list_for_account(actor)
    assert id == s.org.id
    assert {:ok, _} = Ritmica.Access.authorize(actor, id, :manage)
    assert {:error, :forbidden} = Ritmica.Access.authorize(actor, other.org.id, :manage)
    assert Workplace.audit_actor(actor) == s.operator.id
    assert {:ok, journal, _} = live(recycle(entered), redirected_to(entered))
    assert has_element?(journal, "#work-journal")
    {:ok, view, _} = live(recycle(entered), "/panel/companies/#{id}/network/locations")
    assert has_element?(view, "#work-branch-menu form[action='/admin/return'] button")

    assert has_element?(
             view,
             "#work-branch-menu [data-workspace-option='#{s.branch.id}']",
             s.branch.name
           )

    assert length(Organizations.workplace_branches(actor)) == 2

    assert redirected_to(post(recycle(entered), "/admin/return")) == "/admin"
    assert {:error, :unauthenticated} = Workplace.authenticate(token, "staff")

    shortcut =
      post(conn, path, %{"section" => "services", "branch" => to_string(second_branch.id)})

    assert redirected_to(shortcut) ==
             RitmicaWeb.NetworkWorkspace.path(id, :services, second_branch.id)

    post(recycle(shortcut), "/admin/return")
    assert {:ok, second} = Workplace.enter_organization(parent, id)
    Workplace.revoke(parent)
    assert {:error, :unauthenticated} = Workplace.authenticate(second, "staff")
  end

  test "an administrator without a journal enters the remaining available working section" do
    s = studio("entry-without-journal")
    admin = account("Reports administrator")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])

    assert {:ok, :admin} =
             Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"journal" => false, "schedule" => false, "customers" => false},
               :any
             )

    conn = staff_conn(admin, "reports-entry@example.test")
    path = RitmicaWeb.ReportNavigation.path(s.org.id, :branch_report, s.branch.id)
    assert {:error, {:live_redirect, %{to: ^path}}} = live(conn, "/panel")

    assert {:error, {:live_redirect, %{to: ^path}}} =
             live(conn, "/panel/companies/#{s.org.id}/network")

    assert {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#work-sidebar-nav a[href='#{path}']")
    assert has_element?(view, "#work-branch-menu a[href='#{path}']")
    refute has_element?(view, "#work-sidebar-nav a[href$='/journal']")
  end

  test "operator edits service contacts and returns to the updated site tab" do
    s = studio("operator-profile")
    conn = work_conn(s.operator, "operator-profile@example.test", "operator")
    {:ok, view, _} = live(conn, "/admin/companies/#{s.org.id}")
    view |> element(".admin-tabs a", "Сайт и запись") |> render_click()
    view |> element("#operator-edit-organization") |> render_click()
    assert has_element?(view, "dialog #operator-contacts")
    form(view, "#operator-contacts", %{name: "Название", email: "wrong"}) |> render_submit()
    assert has_element?(view, "dialog input[name=email][aria-invalid=true]")
    assert Repo.reload!(s.org).name == s.org.name

    form(view, "#operator-contacts", %{name: "Новое название", email: ""}) |> render_submit()
    assert has_element?(view, "h1", "Новое название")
    refute has_element?(view, "#operator-contacts")
    assert {:error, :not_found} = Organizations.get_onboarding_card(s.operator.id, s.org.id)
  end

  test "operator creates and opens a branch and changes one organization module" do
    s = studio("operator-branches")
    conn = work_conn(s.operator, "operator-branches@example.test", "operator")
    path = "/admin/companies/#{s.org.id}"
    {:ok, view, _} = live(conn, path)
    view |> element(".admin-tabs a", "Локации") |> render_click()
    view |> element("#add-operator-branch") |> render_click()

    assert render_submit(
             form(view, "#operator-create-branch", %{name: "", time_zone: "Europe/Moscow"})
           ) =~ "Заполните поле"

    view
    |> form("#operator-create-branch", %{
      name: "Вторая локация",
      address: "Садовая 2",
      time_zone: "Europe/Moscow"
    })
    |> render_submit()

    assert has_element?(view, "h2", "Вторая локация")
    assert has_element?(view, "dd", "Садовая 2")
    assert has_element?(view, "a", "Открыть расписание локации")
    view |> element("ritmica-toast button[phx-click=undo-operator-branch]") |> render_click()

    refute Repo.get_by(Ritmica.Organizations.Branch,
             organization_id: s.org.id,
             name: "Вторая локация"
           )

    assert has_element?(view, "ritmica-toast", "Действие отменено.")
    view |> element(".admin-tabs a", "Модули") |> render_click()
    before = Repo.reload!(s.org).enabled_blocks
    key = "advertising"
    render_change(view, "toggle-block", %{"block" => key, "enabled" => "on"})
    assert :advertising in Repo.reload!(s.org).enabled_blocks
    render_change(view, "toggle-block", %{"block" => key})
    assert has_element?(view, "dialog", "Отключить модуль «Реклама и атрибуция»?")
    assert :advertising in Repo.reload!(s.org).enabled_blocks
    view |> element("dialog button", "Отмена") |> render_click()
    refute has_element?(view, "dialog")
    assert :advertising in Repo.reload!(s.org).enabled_blocks
    render_change(view, "toggle-block", %{"block" => key})
    view |> element("dialog button", "Отключить") |> render_click()
    assert Enum.sort(Repo.reload!(s.org).enabled_blocks) == Enum.sort(before -- [:advertising])
  end

  test "operator can undo saving new integration credentials directly from the toast" do
    actor = operator()
    conn = work_conn(actor, "integration-toast@example.test", "operator")
    {:ok, view, _} = live(conn, "/admin/integrations?configure=dadata")
    view |> form("#integration-dadata", %{"token" => "local-token"}) |> render_submit()
    assert Ritmica.PlatformIntegrations.configured?("dadata")
    view |> element("ritmica-toast button[phx-click=undo-integration]") |> render_click()
    assert has_element?(view, "ritmica-toast", "Действие отменено.")
    refute Ritmica.PlatformIntegrations.configured?("dadata")
    refute has_element?(view, "ritmica-toast button[phx-click=undo-integration]")
  end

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

  test "password recovery revokes sessions and enables mail-independent role-scoped login" do
    studio = studio("password-reset")
    email = "password-owner@example.test"
    conn = staff_conn(studio.owner, email)
    old_session = Plug.Conn.get_session(conn, "workplace_staff")
    Ritmica.WorkplaceFixtures.age_workplace_challenges(studio.owner.id)
    browser = Workplace.random_token()
    {:ok, id} = Workplace.issue(email, "staff", browser, {127, 0, 0, 1})

    job =
      Enum.find(all_enqueued(worker: Mail.Worker), fn job ->
        Repo.get!(Mail.SystemDelivery, job.args["delivery_id"]).system_key == id
      end)

    :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{text: text}}
    [code] = Regex.run(~r/\b\d{6}\b/, text)
    password = "correct horse violet tulip"

    assert {:error, :weak_password} =
             Workplace.reset_password("staff", browser, id, code, "short")

    assert {:ok, _} = Workplace.reset_password("staff", browser, id, code, password)
    assert {:error, :unauthenticated} = Workplace.authenticate(old_session, "staff")

    assert {:error, :invalid_code} =
             Workplace.reset_password("staff", browser, id, code, password)

    assert {:error, :invalid_login} = Workplace.password_login(email, password, "operator")
    denied = post(build_conn(), "/panel/sign-in", %{"email" => email, "password" => "wrong"})
    assert html_response(denied, 401) =~ "Не удалось войти. Проверьте адрес почты и пароль."
    assert {:ok, token} = Workplace.password_login(email, password, "staff")
    assert {:ok, _} = Workplace.authenticate(token, "staff")
  end

  test "a fresh password session can request the confirmation code for a shift cancellation" do
    s = studio("password-session-shift")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, [_]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "shift-visit", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    email = "password-session-shift@example.test"
    password = "violet-horse-test-password"
    assert {:ok, _} = Workplace.provision_staff_password(s.owner.id, s.org.id, email, password)

    login = post(build_conn(), "/panel/sign-in", %{email: email, password: password})
    assert redirected_to(login) == "/panel/initial-password"
    conn = post(recycle(login), "/panel/initial-password", %{choice: "skip"})
    assert redirected_to(conn) == "/panel"

    path = "/panel/companies/#{s.org.id}/settings/schedule?day=#{s.day}"
    assert {:ok, view, _} = live(recycle(conn), path)
    assert render_click(element(view, "[phx-click=preview-shift]")) =~ "Индивидуальные визиты 1"
    assert_patch(view)

    assert render_click(element(view, "[phx-click=request-shift-code]")) =~ "Код отправлен"
    assert has_element?(view, "form[phx-submit=confirm-shift] input[name=code]")
    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: ^email, text: message}}
    assert message =~ "Код подтверждения массовой отмены"
  end

  defmodule RecoverySMS do
    def send(:default, phone, message) do
      Kernel.send(self(), {:sms, phone, message})
      {:ok, "test-id"}
    end
  end

  test "recovery checks the code before accepting a password over either channel" do
    s = studio("recovery-steps")
    email = "recovery-steps@example.test"
    phone = "+12025550142"
    {:ok, credential} = Workplace.provision_address(s.owner.id, email)
    Repo.update!(Ecto.Changeset.change(credential, verified_recovery_phone: phone))
    previous = Application.get_env(:ritmica, :workplace_sms_adapter)
    Application.put_env(:ritmica, :workplace_sms_adapter, RecoverySMS)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :workplace_sms_adapter, previous),
        else: Application.delete_env(:ritmica, :workplace_sms_adapter)
    end)

    for contact <- [email, phone] do
      start = get(build_conn(), "/panel/password")
      assert html_response(start, 200) =~ "Телефон или почта"
      challenge = post(recycle(start), "/panel/password", %{email: contact})
      html = html_response(challenge, 200)
      assert html =~ "Введите код подтверждения"
      refute html =~ "autocomplete=\"new-password\""
      blocked = post(recycle(challenge), "/panel/verify", %{password: "a test only password"})
      assert html_response(blocked, 422) =~ "Запросите новый код"

      message =
        if contact == email do
          [job] = all_enqueued(worker: Mail.Worker)
          :ok = Mail.Worker.perform(job)
          assert_receive {:work_mail, %{text: text}}
          text
        else
          assert_receive {:sms, ^phone, text}
          text
        end

      [code] = Regex.run(~r/\b\d{6}\b/, message)
      proof = post(recycle(challenge), "/panel/confirm-code", %{code: code})
      assert html_response(proof, 200) =~ "autocomplete=\"new-password\""
      assert html_response(post(recycle(challenge), "/panel/confirm-code", %{code: code}), 422)
      password = "test only password " <> contact

      assert redirected_to(post(recycle(proof), "/panel/verify", %{password: password})) ==
               "/panel"

      assert html_response(post(recycle(proof), "/panel/verify", %{password: password}), 422)
      assert {:ok, _} = Workplace.password_login(email, password, "staff")
    end
  end

  test "direct staff creation grants access without mail, offers an optional first password change and protects existing accounts" do
    s = studio("direct-employee")
    initial = "studio initial password"
    changed = "employee private password"

    for choice <- ["skip", "change"] do
      email = choice <> "@example.test"

      create = fn password ->
        Identity.create_staff(
          s.owner.id,
          s.org.id,
          email,
          "Desk",
          :admin,
          [s.branch.id],
          password,
          []
        )
      end

      assert {:ok, member} = create.(initial)
      assert {:error, _} = create.("replacement password")
      assert member.role == :admin
      assert [] == all_enqueued(worker: Mail.Worker)
      conn = post(build_conn(), "/panel/sign-in", %{email: email, password: initial})
      assert redirected_to(conn) == "/panel/initial-password"

      assert html_response(get(recycle(conn), "/panel/initial-password"), 200) =~
               "Оставить текущий пароль"

      params = if choice == "skip", do: %{choice: "skip"}, else: %{password: changed}
      assert redirected_to(post(recycle(conn), "/panel/initial-password", params)) == "/panel"
      password = if choice == "skip", do: initial, else: changed

      assert redirected_to(
               post(build_conn(), "/panel/sign-in", %{email: email, password: password})
             ) == "/panel"

      if choice == "change",
        do: assert({:error, :invalid_login} = Workplace.password_login(email, initial, "staff"))
    end
  end

  test "the team manager can replace a managed login and invalidate old sessions" do
    s = studio("staff-managed-login")

    assert {:ok, member} =
             Identity.create_staff(
               s.owner.id,
               s.org.id,
               "old@example.test",
               "Desk",
               :admin,
               [s.branch.id],
               "initial password",
               []
             )

    assert {:ok, token} =
             Workplace.password_login("old@example.test", "initial password", "staff")

    assert {:ok, %{editable: true}} =
             Workplace.staff_login_settings(s.owner.id, s.org.id, member.account_id)

    assert {:error, _} =
             Workplace.update_staff_credentials(
               member.account_id,
               s.org.id,
               member.account_id,
               "self@example.test",
               "different password"
             )

    assert {:error, :weak_password} =
             Workplace.update_staff_credentials(
               s.owner.id,
               s.org.id,
               member.account_id,
               "new@example.test",
               "short"
             )

    assert {:ok, :updated} =
             Workplace.update_staff_credentials(
               s.owner.id,
               s.org.id,
               member.account_id,
               "new@example.test",
               "different password"
             )

    assert {:error, :stale_editor} =
             Workplace.update_staff_credentials(
               s.owner.id,
               s.org.id,
               member.account_id,
               "old@example.test",
               "stale password",
               "old@example.test"
             )

    assert {:error, _} = Workplace.authenticate(token, "staff")
    assert {:error, _} = Workplace.password_login("old@example.test", "initial password", "staff")
    assert {:ok, _} = Workplace.password_login("new@example.test", "different password", "staff")

    assert {:ok, :updated} =
             Workplace.update_staff_credentials(
               s.owner.id,
               s.org.id,
               member.account_id,
               "renamed@example.test",
               ""
             )

    assert {:ok, _} =
             Workplace.password_login("renamed@example.test", "different password", "staff")
  end

  test "only an owner of both organizations can share and manage an organization-provisioned login" do
    first = studio("managed-first")
    second = studio("managed-second")
    email = "shared-staff@example.test"

    {:ok, employee} =
      Identity.create_staff(
        first.owner.id,
        first.org.id,
        email,
        "Trainer",
        :admin,
        [first.branch.id],
        "initial password",
        []
      )

    {:ok, invitation} =
      Identity.invite_staff(second.owner.id, second.org.id, email, "Trainer", :admin, [
        second.branch.id
      ])

    assert {:error, :email_verification_required} =
             Identity.accept_invitation(employee.account_id, invitation.token)

    {:ok, owner_invitation} =
      Identity.invite(second.owner.id, second.org.id, first.owner.id, :owner)

    {:ok, _} = Identity.accept_invitation(first.owner.id, owner_invitation.token)

    {:ok, invitation} =
      Identity.invite_staff(first.owner.id, second.org.id, email, "Trainer", :admin, [
        second.branch.id
      ])

    assert {:ok, _} = Identity.accept_invitation(employee.account_id, invitation.token)

    assert {:ok, %{editable: false}} =
             Workplace.staff_login_settings(second.owner.id, second.org.id, employee.account_id)

    assert {:error, :forbidden} =
             Workplace.update_staff_credentials(
               second.owner.id,
               second.org.id,
               employee.account_id,
               email,
               "changed password"
             )

    assert {:ok, :updated} =
             Workplace.update_staff_credentials(
               first.owner.id,
               second.org.id,
               employee.account_id,
               email,
               "changed password"
             )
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
    path = "/panel/companies/#{org}/visits/#{id}"
    assert redirected_to(get(build_conn(), path)) == "/panel/sign-in"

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
    assert_redirect(view, "/panel/sign-in")
  end

  test "account language applies to HTTP pages, connected settings and calendar messages" do
    s = studio("language-switch")
    path = "/panel/companies/#{s.org.id}/settings?branch=#{s.branch.id}"
    conn = staff_conn(s.owner, "language-owner@example.test")
    english = post(conn, "/panel/language", %{"locale" => "en", "return_to" => path})
    assert redirected_to(english) == path

    page = english |> recycle() |> get(path)
    assert html_response(page, 200) =~ ~s(<html lang="en">)
    assert {:ok, settings, _} = live(page)
    assert has_element?(settings, "h1", "Settings")
    assert has_element?(settings, ".work-account-trigger", s.owner.name)
    assert has_element?(settings, "#work-account-menu button[aria-label='Dark mode']")

    assert has_element?(
             settings,
             "#work-account-menu button[name=locale][value=en][aria-pressed=true]"
           )

    assert has_element?(settings, "main nav a", "Location settings")

    assert {:ok, rules, _} =
             settings
             |> element("main nav a", "Location settings")
             |> render_click()
             |> follow_redirect(page)

    refute has_element?(rules, "header .work-back-link", "Back to settings")
    assert has_element?(rules, "h1", "Location settings")

    russian = post(recycle(page), "/panel/language", %{"locale" => "ru", "return_to" => path})
    assert {:ok, settings, _} = live(recycle(russian), path)
    assert has_element?(settings, "h1", "Настройки")

    assert has_element?(
             settings,
             "#work-account-menu button[name=locale][value=ru][aria-pressed=true]"
           )
  end

  test "operator language retains the search and accepts supported locales only" do
    conn = work_conn(operator(), "language-operator@example.test", "operator")
    path = "/admin?q=studio"
    english = post(conn, "/admin/language", %{"locale" => "en", "return_to" => path})
    assert redirected_to(english) == path
    assert {:ok, view, _} = live(recycle(english), path)
    assert has_element?(view, "#work-account-menu", "Sign out")
    assert has_element?(view, "#operator-search input[name=q][value=studio]")

    assert has_element?(
             view,
             "#work-account-menu button[name=locale][value=en][aria-pressed=true]"
           )

    assert response(post(conn, "/admin/language", %{"locale" => "unknown"}), 400) == ""
  end

  test "branch quick panel seeds five favorites, supports removal, and adds from a section header" do
    s = studio("branch-panel-navigation")
    conn = staff_conn(s.owner, "panel-navigation@example.test")
    path = RitmicaWeb.StudioNavigation.path(s.org.id, "categories", s.branch.id)
    {:ok, view, _} = live(conn, path)

    assert has_element?(view, "#branch-panel-header")
    assert render(element(view, "#branch-panel-star-portal")) =~ "Добавить в избранное"
    refute has_element?(view, ".branch-quick-panel")
    render_click(element(view, "#work-account-menu button[phx-value-enabled=true]"))
    assert has_element?(view, "button[phx-value-enabled=true][aria-pressed=true]")

    refute has_element?(view, ".branch-quick-panel details[open]")
    refute has_element?(view, ".branch-quick-panel summary", "Сотрудники")

    for key <- ~w(journal clients services work_schedule day_overview) do
      assert has_element?(view, ".branch-quick-panel [data-panel-remove='#{key}']")
    end

    refute has_element?(view, ".branch-quick-panel [phx-click=panel-favorite]")

    render_click(with_target(view, "#workplace-sidebar"), "panel-favorite", %{
      "key" => "categories",
      "selected" => "true"
    })

    assert has_element?(
             view,
             "#work-nav-favorites.is-active details[open]"
           )

    refute has_element?(view, "#work-nav-schedule details[open]")
    assert has_element?(view, "#work-nav-favorites a[href='#{path}'][aria-current=page]")
    render_click(element(view, "[data-panel-remove='categories']"))
    refute has_element?(view, ".branch-quick-panel a[href='#{path}']")
    refute has_element?(view, "#work-nav-favorites details[open]")

    {:ok, reopened, _} = live(conn, path)
    assert has_element?(reopened, ".branch-quick-panel")

    assert has_element?(
             reopened,
             ".branch-panel-grid a[aria-label='Записать на услугу'][href*='new=1']"
           )

    journal = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"
    {:ok, scheduled, _} = live(conn, journal)

    assert has_element?(scheduled, "#work-nav-journal a[href='#{journal}'][aria-current=page]")
    refute has_element?(scheduled, "#work-nav-favorites details[open]")
    assert has_element?(scheduled, "#work-nav-favorites a[href='#{journal}']")
    refute has_element?(scheduled, "#work-nav-favorites a[aria-current=page]")

    render_click(element(reopened, "#branch-panel-all-sections"))
    assert has_element?(reopened, "nav[aria-label='Рабочие разделы']")
    refute has_element?(reopened, ".branch-quick-panel")
  end

  test "the sidebar keeps authorized destinations and the selected branch across workspaces" do
    alias RitmicaWeb.{GroupNavigation, OperationsNavigation, StudioNavigation}

    s = studio("shared-navigation")

    photo =
      "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACAQMAAABIeJ9nAAAAA1BMVEXVsJVImANyAAAADElEQVQI12NgYGAAAAAEAAEnNCcKAAAAAElFTkSuQmCC"

    {:ok, person} =
      Ritmica.Catalog.create_performer(s.owner.id, s.org.id, %{name: "Owner", photo_data: photo})

    {:ok, _} = Ritmica.Catalog.link_performer_account(s.owner.id, s.org.id, person.id, s.owner.id)
    branch = add_branch(s, "West")
    assert {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])

    journal = "/panel/companies/#{s.org.id}/locations/#{branch.id}/journal"
    clients = OperationsNavigation.path(s.org.id, :clients, branch.id)
    settings = StudioNavigation.path(s.org.id, :settings_index, branch.id)
    groups = GroupNavigation.path(s.org.id, branch.id)
    conn = staff_conn(s.owner, "owner-navigation@example.test")

    for path <- [journal, clients, settings, groups] do
      assert {:ok, view, _} = live(conn, path)

      if path == journal do
        refute has_element?(view, ".journal-add-person")

        assert has_element?(
                 view,
                 "header .journal-modes.header-tabs a[aria-current=page]",
                 "Записи"
               )
      else
        refute has_element?(view, ".journal-topline")
      end

      assert has_element?(view, "#work-branch-menu a[href*='add_branch=1']", "Добавить")
      assert has_element?(view, "#work-account-menu form[action='/panel/sign-out']")
      assert has_element?(view, ".work-branch-trigger", branch.name)

      assert has_element?(
               view,
               ".work-account-trigger[popovertarget=work-account-menu]",
               s.owner.name
             )

      assert has_element?(
               view,
               ~s(.work-account-trigger .staff-avatar img[src="#{person.thumbnail_data}"])
             )

      assert has_element?(view, "#work-account-menu [data-theme-mode=system]")
      assert has_element?(view, "#work-sidebar-nav a[aria-current=page][href='#{path}']")

      navigation = if path in [journal, groups], do: "patch", else: "navigate"
      calendar_path = if path == groups, do: groups, else: journal

      assert has_element?(
               view,
               "#sidebar-journal-calendar[data-navigation='#{navigation}'][data-journal^='#{calendar_path}']"
             )

      for href <- [journal, clients, settings, groups] do
        assert has_element?(view, "#work-sidebar-nav a[href='#{href}']")
      end
    end

    user = account("Trainer navigation")
    grant(s.owner, s.org, user, :performer, [branch])
    linked = performer(s, "Trainer navigation", branch)
    {:ok, _} = Ritmica.Catalog.link_performer_account(s.owner.id, s.org.id, linked.id, user.id)
    trainer_conn = staff_conn(user, "trainer-navigation@example.test")
    assert {:ok, view, _} = live(trainer_conn, clients)
    assert has_element?(view, "#work-sidebar-nav a[href='#{journal}']", "Расписание")
    refute has_element?(view, "#work-branch-menu a", s.branch.name)
    refute has_element?(view, "#work-sidebar-nav a[href='#{settings}']")
    refute has_element?(view, "#work-sidebar-nav a[href='#{groups}']")

    schedule = "/panel/companies/#{s.org.id}/locations/#{branch.id}/work-schedule"
    schedule_visible = has_element?(view, "#work-sidebar-nav a[href='#{schedule}']")
    render_click(element(view, "#work-account-menu button[phx-value-enabled=true]"))

    assert has_element?(view, "#work-nav-journal a[href='#{journal}']")
    refute has_element?(view, ".branch-panel-grid a[aria-label='Записать на услугу']")
    refute has_element?(view, ".branch-panel-grid a[aria-label='Групповые занятия']")
    refute has_element?(view, ".branch-panel-grid a[aria-label='Персональные занятия']")
    assert has_element?(view, ".branch-panel-grid a[href='#{schedule}']") == schedule_visible
  end

  test "a managed Pro sidebar preserves every destination through promotion and workspace navigation" do
    alias Ritmica.Publication

    alias RitmicaWeb.{
      FinanceNavigation,
      GroupNavigation,
      GrowthNavigation,
      OperationsNavigation,
      ReportNavigation,
      StudioNavigation
    }

    s = Ritmica.ReadProfile.managed(:pro, "managed-sidebar")

    {:ok, west} =
      Organizations.create_branch(s.owner.id, s.org.id, %{
        name: "West location",
        address: "West street 1",
        time_zone: "Europe/Moscow",
        spaces: [Ritmica.Spaces.default_attrs()]
      })

    performer(s)
    performer(s, "West staff", west)

    org = s.org.id
    branch = west.id
    first = s.branch.id

    assert {:ok, _} =
             Organizations.set_blocks(s.operator.id, org, [
               :online_booking,
               :group_classes,
               :payments,
               :passes_and_gift_cards,
               :crm,
               :advertising,
               :reports_and_payroll
             ])

    {:ok, other_form} =
      Publication.create_form(s.owner.id, org, %{
        "name" => "Other location's form",
        "slug" => "east",
        "type" => "classic",
        "branch_ids" => [first]
      })

    {:ok, local_form} =
      Publication.create_form(s.owner.id, org, %{
        "name" => "West form",
        "slug" => "west",
        "type" => "classic",
        "branch_ids" => [branch]
      })

    {:ok, shared_form} =
      Publication.create_form(s.owner.id, org, %{
        "name" => "Shared form",
        "slug" => "shared",
        "type" => "classic"
      })

    base = "/panel/companies/#{org}"
    booking = base <> "/online-booking"
    promotion = booking <> "?branch=#{branch}"
    local_editor = base <> "/settings/online-booking?branch=#{branch}"
    journal = base <> "/locations/#{branch}/journal"
    settings = StudioNavigation.path(org, :settings_index, branch)
    conn = staff_conn(s.owner, "managed-sidebar-owner@example.test")
    {:ok, journal_view, _} = live(conn, journal)
    expected = sidebar_destinations(journal_view)

    assert_pro_schedule_group(journal_view, journal)
    assert has_element?(journal_view, "#work-sidebar-nav a", "Онлайн-запись")
    assert has_element?(journal_view, "#work-sidebar-nav a", "Источники и расходы")
    assert has_element?(journal_view, "#work-sidebar-nav a", "Финансовые операции")

    {:ok, summary, _} = live(conn, promotion)
    assert_working_sidebar(summary, expected, branch, journal, promotion)
    assert has_element?(summary, "#configure-booking[href='#{local_editor}']")
    {:ok, index, _} = live(conn, settings)
    assert has_element?(index, "main nav h2", "Онлайн-запись")
    refute has_element?(index, "main nav h2 a", "Онлайн-запись")
    assert has_element?(index, "main nav a[href='#{local_editor}']", "Страница")

    {:ok, editor, _} = live(conn, local_editor <> "&form=#{local_form.id}")
    assert_working_sidebar(editor, expected, branch, journal, settings)
    refute has_element?(editor, "header a[href*='/network/settings']", "К компании")

    # The form can refer to a different or shared working scope. The navigation still belongs to West.
    for form <- [other_form, shared_form] do
      {:ok, view, _} = live(conn, local_editor <> "&form=#{form.id}")
      assert_working_sidebar(view, expected, branch, journal, settings)
      assert has_element?(view, "main", "Требуется сверить")
    end

    refute has_element?(editor, "main a[href*='/release']")
    assert has_element?(editor, "h1", "Настройки онлайн-записи")
    # Old bookmarks recover the uniquely bound location and explicit branch takes precedence.
    for target <- [
          booking <> "/release?form=#{local_form.id}",
          booking <> "/release?branch=#{branch}&form=#{other_form.id}",
          booking <> "/release?branch=#{branch}&form=#{shared_form.id}"
        ] do
      {:ok, view, _} = live(conn, target)
      assert_working_sidebar(view, expected, branch, journal, settings)
      refute has_element?(view, "main #site-review")
    end

    returned = editor

    for section <- ~w(page scenario fields login theme layout links preview address) do
      render_patch(returned, local_editor <> "&form=#{local_form.id}&tab=#{section}")
      assert_working_sidebar(returned, expected, branch, journal, settings)
    end

    availability = booking <> "/availability"

    assert has_element?(
             returned,
             "header #branch-settings-tabs a[href^='#{availability}'][href*='branch=#{branch}']"
           )

    {:ok, rules, _} =
      returned
      |> element("header #branch-settings-tabs a[href^='#{availability}']")
      |> render_click()
      |> follow_redirect(conn)

    assert_working_sidebar(rules, expected, branch, journal, settings)
    assert has_element?(rules, "#editor-availability-#{branch} [name=booking_step_minutes]")

    assert has_element?(
             rules,
             "#editor-availability-#{branch} [name=cancellation_notice_minutes]"
           )

    refute has_element?(rules, "#editor-availability-#{first}")
    assert has_element?(rules, "h2", "Возвраты при поздней отмене и неявке")

    rules
    |> form("#editor-availability-#{branch}",
      booking_notice_minutes: "30",
      cancellation_notice_minutes: "90"
    )
    |> render_submit()

    assert %{booking_notice_minutes: 30, cancellation_notice_minutes: 90} = Repo.reload!(west)

    assert Repo.reload!(s.branch).cancellation_notice_minutes ==
             s.branch.cancellation_notice_minutes

    for {target, active} <- [
          {availability <> "?branch=#{branch}&via=settings", settings},
          {base <> "/network/payments?branch=#{branch}&via=booking", settings},
          {base <> "/network/channels/site?branch=#{branch}",
           base <> "/network/channels/site?branch=#{branch}"},
          {base <> "/network/channels/app?branch=#{branch}",
           base <> "/network/channels/app?branch=#{branch}"},
          {GrowthNavigation.path(org, :sources, branch),
           GrowthNavigation.path(org, :sources, branch)},
          {GrowthNavigation.path(org, :conversions, branch),
           GrowthNavigation.path(org, :conversions, branch)},
          {OperationsNavigation.path(org, :clients, branch),
           OperationsNavigation.path(org, :clients, branch)},
          {FinanceNavigation.path(org, :cash, branch),
           FinanceNavigation.path(org, :cash, branch)},
          {ReportNavigation.path(org, :network_report, branch),
           ReportNavigation.path(org, :network_report, branch)},
          {base <> "/network/settings/profile?branch=#{branch}", settings},
          {settings, settings},
          {GroupNavigation.path(org, branch), GroupNavigation.path(org, branch)},
          {base <> "/locations/#{branch}/work-schedule",
           base <> "/locations/#{branch}/work-schedule"}
        ] do
      {:ok, view, _} = live(conn, target)
      assert_working_sidebar(view, expected, branch, journal, active)

      if String.contains?(target, "/network/channels/") do
        assert has_element?(view, "main", "В разработке")
      end
    end

    # A bookmark without a location requires an explicit choice.
    first_journal = base <> "/locations/#{first}/journal"
    {:ok, first_view, _} = live(conn, first_journal)
    first_expected = sidebar_destinations(first_view)
    {:ok, all_rules, _} = live(conn, availability)

    assert has_element?(all_rules, "main", "Выберите локацию")
    refute has_element?(all_rules, "form[id^=editor-availability]")
    {:ok, old_rules, _} = live(conn, availability <> "?form=#{local_form.id}")
    assert_working_sidebar(old_rules, expected, branch, journal, settings)
    assert has_element?(old_rules, "#editor-availability-#{branch}")
    refute has_element?(old_rules, "#editor-availability-#{first}")

    # Promotion and settings have independent favorites.
    {:ok, editor, _} = live(conn, local_editor <> "&form=#{local_form.id}")

    render_click(with_target(editor, "#workplace-sidebar"), "panel-favorite", %{
      "key" => "booking_settings",
      "selected" => "true"
    })

    render_click(element(editor, "#work-account-menu button[phx-value-enabled=true]"))

    {:ok, favorite_release, _} =
      live(conn, booking <> "/release?form=#{local_form.id}&branch=#{branch}")

    assert has_element?(favorite_release, "nav[aria-label='Быстрая панель']")

    assert has_element?(
             favorite_release,
             "#work-nav-favorites a[href='#{local_editor}'][aria-current=page]"
           )

    assert render(element(favorite_release, "#branch-panel-star-portal")) =~
             "Убрать из избранного"

    assert has_element?(favorite_release, "#sidebar-journal-calendar")

    {:ok, changed, _} =
      favorite_release
      |> element("#work-branch-menu a[data-workspace-option='#{first}']")
      |> render_click()
      |> follow_redirect(conn, base <> "/settings/online-booking?branch=#{first}")

    assert_working_sidebar(
      changed,
      first_expected,
      first,
      first_journal,
      StudioNavigation.path(org, :settings_index, first)
    )

    assert render(element(changed, "#branch-panel-star-portal")) =~ "Добавить в избранное"
  end

  defp sidebar_destinations(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#work-sidebar-nav a")
    |> Enum.map(fn link ->
      [href] = LazyHTML.attribute(link, "href")
      {href, String.trim(LazyHTML.text(link))}
    end)
  end

  defp assert_working_sidebar(view, expected, branch, journal, active) do
    assert has_element?(view, "#workplace-sidebar[data-workspace-branch='#{branch}']")
    assert sidebar_destinations(view) == expected
    assert_pro_schedule_group(view, journal)

    assert has_element?(
             view,
             "#work-branch-menu a[data-workspace-option='#{branch}'][aria-current=true]"
           )

    assert has_element?(view, "#work-sidebar-nav a[href='#{active}'][aria-current=page]")

    calendar_path = if String.ends_with?(active, "/groups"), do: active, else: journal
    assert has_element?(view, "#sidebar-journal-calendar[data-journal^='#{calendar_path}']")
    assert has_element?(view, "#branch-panel-star-portal")
  end

  defp assert_pro_schedule_group(view, journal) do
    group = "#work-nav-schedule [aria-label='Расписание']"
    assert has_element?(view, group <> " details")

    expected =
      for suffix <- ~w(journal groups personal-schedule work-schedule) do
        String.replace_suffix(journal, "journal", suffix)
      end

    links =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(group <> " .work-nav-children a")
      |> LazyHTML.attribute("href")

    assert links == expected

    for {path, label} <-
          Enum.zip(expected, [
            "Журнал записей",
            "Групповые занятия",
            "Персональные занятия",
            "График работы"
          ]) do
      assert has_element?(view, group <> " a[href='#{path}']", label)
    end

    refute has_element?(
             view,
             "#work-sidebar-nav > .work-nav-group:not(#work-nav-schedule) a[href='#{List.last(expected)}']"
           )
  end

  test "a performer with one membership goes to their working day" do
    s = studio("single-performer-workplace")
    user = account("Only performer")
    grant(s.owner, s.org, user, :performer, [s.branch])
    conn = staff_conn(user, "only-performer@example.test")

    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"
    picker = "/panel/companies/#{s.org.id}"
    assert {:error, {:live_redirect, %{to: ^picker}}} = live(conn, "/panel")
    assert {:ok, _, picker_html} = live(conn, picker)
    assert picker_html =~ "Вам пока не назначили место работы"
    assert {:ok, view, html} = live(conn, path)
    assert html =~ "Для работы нужна активная карточка сотрудника"
    assert has_element?(view, "[role=alert]", "Для работы нужна активная карточка сотрудника")
    refute has_element?(view, "#work-journal")

    person = performer(s)
    {:ok, _} = Ritmica.Catalog.link_performer_account(s.owner.id, s.org.id, person.id, user.id)
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#work-journal", "На этот день визитов нет")
    assert has_element?(view, "#journal-new-booking")
    view |> element("#journal-new-booking") |> render_click()
    assert has_element?(view, "#new-booking-sheet")
    refute has_element?(view, "#new-booking-sheet button[phx-click=add-category]")
    refute has_element?(view, "#new-booking-sheet button[phx-click=save-series-template]")
    assert has_element?(view, "#work-account-menu", user.name)
    refute has_element?(view, ".journal-add-person")

    refute has_element?(
             view,
             "#journal-more, #journal-more-menu, #journal-waitlist, #journal-window-post"
           )

    refute has_element?(view, "nav[aria-label='Вид журнала']")
    refute has_element?(view, "[role=combobox][aria-controls*=payment_status]")
  end

  test "an owner opens a single branch directly and switches organizations from the sidebar" do
    s = studio("owner-entry")
    conn = staff_conn(s.owner, "owner-entry@example.test")
    organization = "/panel/companies/#{s.org.id}"
    overview = "#{organization}/network/overview?branch=#{s.branch.id}"

    journal = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"
    assert {:error, {:live_redirect, %{to: ^journal}}} = live(conn, "/panel")

    second = add_branch(s, "Another branch")
    assert {:error, {:live_redirect, %{to: ^journal}}} = live(conn, "/panel")
    assert {:ok, _, html} = live(conn, organization)
    assert html =~ s.branch.name
    assert html =~ second.name

    other = business(s.operator, "second-owner-entry", s.owner)
    other_second = add_branch(other)
    other_journal = "/panel/companies/#{other.org.id}/locations/#{other.branch.id}/journal"

    other_second_journal =
      "/panel/companies/#{other.org.id}/locations/#{other_second.id}/journal"

    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])
    assert {:error, {:live_redirect, %{to: ^journal}}} = live(conn, "/panel")
    assert {:error, {:live_redirect, %{to: ^journal}}} = live(conn, "#{organization}/network")

    second_journal = "/panel/companies/#{s.org.id}/locations/#{second.id}/journal"

    assert {:error, {:live_redirect, %{to: ^second_journal}}} =
             live(conn, "#{organization}/network?branch=#{second.id}")

    assert {:ok, network, _} = live(conn, overview)
    refute has_element?(network, "#work-branch-menu a", "К компаниям")

    selector = "#work-branch-menu a[data-workspace-organization='#{other.org.id}']"
    assert has_element?(network, "#{selector}[href='#{other_journal}']")

    [targets] =
      network
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("data-workspace-branch-paths")

    assert Jason.decode!(targets) == %{
             to_string(other.branch.id) => other_journal,
             to_string(other_second.id) => other_second_journal
           }

    network
    |> element(selector, other.org.name)
    |> render_click()

    assert_redirect(network, other_journal)
  end

  test "new admin and panel entry points use separate sign-ins and old GET links redirect" do
    assert {:error, {:redirect, %{to: "/admin/sign-in"}}} = live(build_conn(), "/admin")
    assert {:error, {:redirect, %{to: "/panel/sign-in"}}} = live(build_conn(), "/panel")

    assert html_response(get(build_conn(), "/admin/sign-in"), 200) =~
             "Вход администратора платформы"

    assert html_response(get(build_conn(), "/panel/sign-in"), 200) =~ "Вход в панель управления"

    for path <- ["/%61dmin/sign-in", "/%70anel/sign-in", "/%6fperator/sign-in"] do
      assert response(get(build_conn(), path), 404)
    end

    for {old, target} <- [
          {"/operator", "/admin"},
          {"/operator/sign-in", "/admin/sign-in"},
          {"/operator/organizations/1?tab=owners", "/admin/companies/1?tab=owners"},
          {"/admin/organizations/1/branches/2/journal?day=2026-12-18",
           "/panel/companies/1/locations/2/journal?day=2026-12-18"},
          {"/admin/invite?token=abc", "/panel/invite?token=abc"}
        ] do
      assert redirected_to(get(build_conn(), old)) == target
    end
  end

  test "register links open only the requested recovery form without sending mail" do
    for area <- ["admin", "panel"] do
      html = get(build_conn(), "/#{area}/register") |> html_response(200)
      page = LazyHTML.from_fragment(html)

      assert html =~ ~s(action="/#{area}/password")
      refute html =~ ~s(action="/#{area}/sign-in")

      assert page |> LazyHTML.query("a.work-brand") |> LazyHTML.attribute("href") ==
               ["/#{area}"]

      assert page |> LazyHTML.query("a.ritmica-recovery-back") |> LazyHTML.attribute("href") ==
               ["/#{area}/sign-in"]
    end

    refute_received {:work_mail, _}
    assert all_enqueued() == []
  end

  test "completing an owner's profile opens the setup panel and the first branch form" do
    email = "owner-profile-navigation@example.test"
    password = "Example-setup-12345"
    attrs = %{"mode" => "pro", "email" => email, "name" => "Новая студия"}

    assert {:ok, org} =
             OwnerSetup.provision(operator().id, "owner-profile-navigation", attrs, password)

    assert {:ok, token} = Workplace.password_login(email, password, "staff")
    conn = Plug.Test.init_test_session(build_conn(), %{"workplace_staff" => token})
    {:ok, view, _} = live(conn, "/panel/companies/#{org}")

    view |> form("#owner-setup", %{"name" => "Моя студия"}) |> render_submit()
    assert_patch(view, RitmicaWeb.SetupNavigation.path(org))
    assert has_element?(view, "#setup-step-profile[data-complete=true]")
    assert has_element?(view, "#setup-step-location[data-complete=false]")

    assert {:error, {:live_redirect, %{to: target}}} =
             view |> element("#setup-next") |> render_click()

    {:ok, locations, _} = live(conn, target)
    assert has_element?(locations, "#branch-create-dialog")
    assert has_element?(locations, "#setup-return[href='/panel/companies/#{org}?setup=1']")

    locations
    |> form("#editor-branch-new", %{
      name: "Первая локация",
      address: "Невский, 5",
      time_zone: "UTC"
    })
    |> render_submit()

    assert {:ok, [%{id: branch}]} =
             Organizations.list_branches(Repo.get!(OwnerSetup, org).setup_owner_id, org)

    assert_patch(
      locations,
      RitmicaWeb.NetworkWorkspace.path(org, :branches, branch, %{"via" => "setup"})
    )

    assert has_element?(
             locations,
             "#setup-return[href='#{RitmicaWeb.SetupNavigation.path(org, branch)}']"
           )
  end

  test "owners resume setup from settings and see a colleague's valid shift in the selected location" do
    s = provisioned_studio("owner-setup-resume")
    colleague = account("Colleague")
    grant(s.owner, s.org, colleague, :admin, [s.branch])
    staff = performer(s)
    second = add_branch(s, "Other location")
    other_staff = performer(s, "Other performer", second)
    today = Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), s.branch)
    tomorrow = Date.add(today, 1)

    shift_attrs = %{kind: :shift, starts_at: ~T[09:00:00], ends_at: ~T[12:00:00]}
    rule(s, staff, Map.put(shift_attrs, :day, Date.add(today, -1)))
    rule(s, other_staff, Map.put(shift_attrs, :day, tomorrow), second)
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [])

    conn = staff_conn(s.owner, "owner-setup-resume@example.test")
    path = RitmicaWeb.SetupNavigation.path(s.org.id, s.branch.id)
    {:ok, initial, _} = live(conn, path)
    assert has_element?(initial, "#setup-step-service[data-complete=true]")
    assert has_element?(initial, "#setup-step-assignment[data-complete=true]")
    assert has_element?(initial, "#setup-manual-status[data-status=pending]")
    assert has_element?(initial, "#setup-public-status[data-status=disabled]")

    assert {:ok, _} =
             Ritmica.Scheduling.save_rule(
               colleague.id,
               s.org.id,
               s.branch.id,
               staff.id,
               Map.put(shift_attrs, :day, tomorrow)
             )

    settings_path = RitmicaWeb.StudioNavigation.path(s.org.id, :settings_index, s.branch.id)
    {:ok, settings, _} = live(conn, settings_path)

    assert {:error, {:live_redirect, %{to: ^path}}} =
             settings |> element("#setting-owner_setup") |> render_click()

    {:ok, resumed, _} = live(conn, path)
    assert has_element?(resumed, "#setup-manual-status[data-status=ready]")
    assert has_element?(resumed, "#setup-public-status[data-status=disabled]")
    assert has_element?(resumed, "#setup-appearance", "можно добавить позже")

    second_path = RitmicaWeb.SetupNavigation.path(s.org.id, second.id)
    {:ok, other_setup, _} = live(conn, second_path)

    assert {:error, {:live_redirect, %{to: new_location}}} =
             other_setup |> element("#setup-new-location") |> render_click()

    {:ok, location_editor, _} = live(conn, new_location)
    assert has_element?(location_editor, "#setup-return[href='#{second_path}']")

    {:ok, invalid, _} =
      live(conn, RitmicaWeb.SetupNavigation.path(s.org.id, 9_223_372_036_854_775_807))

    assert has_element?(invalid, "[role=alert]", "Выбранная локация недоступна")
    refute has_element?(invalid, "#setup-panel")
  end

  test "an invitation shows only its authorized summary and reopens an accepted workplace" do
    s = studio("workplace-invite")
    add_branch(s, "Unauthorized branch")
    target = account("Invited desk")
    wrong = account("Another desk")
    grant(s.owner, s.org, wrong, :admin, [s.branch])
    business(s.operator, "existing-workplace", target)

    assert {:ok, %{token: token}} =
             Identity.invite(s.owner.id, s.org.id, target.id, :admin, [s.branch.id])

    guest = get(build_conn(), "/panel/invite", %{"token" => token})
    assert redirected_to(guest) == "/panel"
    assert Plug.Conn.get_session(guest, "workplace_invite") == token
    assert html_response(get(guest, "/panel/sign-in"), 200) =~ "Приглашение"
    assert html_response(get(guest, "/panel/sign-in"), 200) =~ s.branch.name

    wrong_conn = staff_conn(wrong, "other-invite@example.test", %{"workplace_invite" => token})
    assert {:ok, view, html} = live(wrong_conn, "/panel")
    assert html =~ "Сменить аккаунт"

    refute has_element?(
             view,
             "section[aria-label='Рабочее приглашение'] button",
             "Принять приглашение"
           )

    target_conn = staff_conn(target, "invited-desk@example.test", %{"workplace_invite" => token})
    assert {:ok, _, html} = live(target_conn, "/panel")
    assert html =~ "Принять приглашение"
    journal = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"
    reopened = get(target_conn, "/panel/invite", %{"token" => token})
    assert redirected_to(reopened) == "/panel"
    accepted = post(recycle(reopened), "/panel/invitation")
    assert redirected_to(accepted) == journal
    refute Plug.Conn.get_session(accepted, "workplace_invite")
    assert {:ok, _, html} = live(target_conn, "/panel")
    assert html =~ "Открыть кабинет"
    assert redirected_to(post(target_conn, "/panel/invitation")) == journal
    assert {:ok, members} = Identity.list_memberships(s.owner.id, s.org.id)
    assert [_] = Enum.filter(members, &(&1.account_id == target.id))
    assert {:ok, [branch]} = Organizations.list_branches(target.id, s.org.id)
    assert branch.id == s.branch.id
  end

  test "operator resumes the contacts wizard and a repeated creation yields one studio" do
    operator = operator()
    conn = work_conn(operator, "operator-stage02@example.test", "operator")
    assert {:ok, view, _} = live(conn, "/admin")
    refute has_element?(view, "#operator-organizations td", "Студия на Неве")

    assert has_element?(view, "#connect-owner")
    {:ok, old_draft} = Ritmica.Organizations.Onboarding.start(operator.id)
    draft_url = "/admin/drafts/#{old_draft.id}"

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

    assert render_submit(draft, "save", contacts) =~ "Почта для входа"
    assert {:ok, list, _} = live(conn, "/admin?tab=drafts")
    assert has_element?(list, "h1", "Компании")
    refute has_element?(list, "a[href*='tab=drafts']")
    assert {:ok, resumed, html} = live(conn, draft_url)
    assert html =~ "Почта для входа"

    assert render_submit(resumed, "save", %{
             "revision" => "2",
             "direction" => "next",
             "owner_name" => "Владелец",
             "owner_email" => "owner-stage02@example.test",
             "branch_name" => "Первая локация",
             "time_zone" => "Europe/Moscow"
           }) =~ "Создать кабинет"

    request = %{
      "revision" => "3",
      "direction" => "finish",
      "blocks" => ["online_booking"],
      "subdomain" => "neva"
    }

    assert render_submit(resumed, "save", %{request | "subdomain" => "not a label"}) =~
             "Используйте буквы"

    assert {:ok, _} = Ritmica.SiteAddresses.validate_subdomain("neva")

    resumed
    |> form("#onboarding-step-3", subdomain: "neva")
    |> render_change()

    refute has_element?(resumed, "#onboarding-step-3 input[name=subdomain][aria-invalid=true]")
    reserved = provisioned_business("neva")

    resumed
    |> form("#onboarding-step-3", subdomain: "neva")
    |> put_submitter("button[value=finish]")
    |> render_submit()

    assert has_element?(resumed, "#onboarding-step-3 input[name=subdomain][aria-invalid=true]")
    assert has_element?(resumed, "#onboarding-step-3 strong", "Первая локация")
    draft_id = draft_url |> String.split("/") |> List.last() |> String.to_integer()

    assert {:ok, %{organization_id: nil, step: 3, data: saved}} =
             Organizations.Onboarding.get(operator.id, draft_id)

    assert saved["email"] == "office-stage02@example.test"
    assert saved["branch_name"] == "Первая локация"
    assert saved["contact_name"] == "Руководитель"

    resumed
    |> element("#onboarding-step-3 button[phx-click=use-address-suggestion]")
    |> render_click()

    [suggestion] =
      resumed
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#onboarding-step-3 input[name=subdomain]")
      |> LazyHTML.attribute("value")

    assert {:ok, host} = Ritmica.SiteAddresses.validate_subdomain(suggestion)
    refute suggestion == "neva"

    assert resumed
           |> form("#onboarding-step-3")
           |> put_submitter("button[value=finish]")
           |> render_submit() =~ "Кабинет создан"

    assert render_submit(resumed, "save", %{request | "subdomain" => suggestion, "blocks" => []}) =~
             "Кабинет создан"

    assert {:ok, orgs} = Ritmica.Organizations.list_for_operator(operator.id)
    assert [%{id: org}] = Enum.filter(orgs, &(&1.name == "Студия на Неве"))
    assert %{host: ^host} = Ritmica.SiteAddresses.permanent(org)
    assert String.starts_with?(Ritmica.SiteAddresses.permanent(reserved.org.id).host, "neva.")

    assert [] == all_enqueued(worker: Ritmica.SiteAddresses.RegRu)

    assert {:ok, registry, _} = live(conn, "/admin?q=#{URI.encode_www_form("СТУДИЯ НА НЕВЕ")}")
    assert has_element?(registry, "#operator-organizations td", "Студия на Неве")

    assert has_element?(
             registry,
             "#operator-organizations a[aria-label='Настройки компании «Студия на Неве»']"
           )

    assert {:ok, %{position: "Управляющая"}} =
             Ritmica.Organizations.get_onboarding_card(operator.id, org)

    assert {:ok, %{id: invitation, accepted: false}} = Identity.owner_invitation(operator.id, org)

    assert {:ok, access, html} = live(conn, "/admin/companies/#{org}?tab=access")
    assert html =~ "Ожидает принятия"
    refute html =~ "owner-stage02@example.test"

    assert access |> element("button", "Отправить повторно") |> render_click() =~ "В очереди"
    assert {:ok, %{id: replaced}} = Identity.owner_invitation(operator.id, org)
    assert replaced != invitation
  end

  test "operator creates a working owner login without saving a password in the draft" do
    alias Ritmica.Organizations.Onboarding

    operator = operator()
    conn = work_conn(operator, "owner-password-operator@example.test", "operator")
    queued_mail = all_enqueued(worker: Mail.Worker)
    {:ok, draft} = Onboarding.start(operator.id)

    {:ok, draft} =
      Onboarding.save_wizard(operator.id, draft.id, draft.revision, 1, :next, %{
        "name" => "Студия с готовым входом",
        "contact_name" => "Ответственное лицо",
        "email" => "office-direct-owner@example.test"
      })

    email = "direct-owner@example.test"

    {:ok, draft} =
      Onboarding.save_wizard(operator.id, draft.id, draft.revision, 2, :next, %{
        "branch_name" => "Первая локация",
        "time_zone" => "Europe/Moscow",
        "owner_name" => "Владелец",
        "owner_email" => email
      })

    {:ok, view, _} = live(conn, "/admin/drafts/#{draft.id}")
    render_change(form(view, "#onboarding-step-3", %{"access_method" => "password"}))

    request = %{
      "revision" => to_string(draft.revision),
      "direction" => "finish",
      "access_method" => "password",
      "password" => "short"
    }

    assert render_submit(view, "save", request) =~ "минимум 12 символов"
    assert %{organization_id: nil, revision: revision} = Repo.reload!(draft)
    assert revision == draft.revision

    password = "initial owner password"
    request = %{request | "password" => password}
    assert render_submit(view, "save", request) =~ "Кабинет создан"
    assert render_submit(view, "save", request) =~ "Кабинет создан"
    assert %{organization_id: org, invitation_id: nil, data: data} = Repo.reload!(draft)
    refute Map.has_key?(data, "password")
    refute inspect(data) =~ password
    assert queued_mail == all_enqueued(worker: Mail.Worker)
    assert {:ok, token} = Workplace.password_login(email, password, "staff")
    assert {:ok, %{account_id: owner}} = Workplace.authenticate(token, "staff")
    assert {:ok, %{role: :owner}} = Ritmica.Access.authorize(owner, org, :manage)

    assert {:ok, access, _} = live(conn, "/admin/companies/#{org}?tab=access")
    assert has_element?(access, ".admin-tabs a[aria-current=page]", "Владельцы")
    refute has_element?(access, "#operator-invite")
  end

  test "operator can create the first owner from an existing organization's access tab" do
    operator = operator()
    conn = work_conn(operator, "existing-org-operator@example.test", "operator")

    {:ok, org} =
      Organizations.create(
        operator.id,
        "existing-org-access",
        %{name: "Существующая студия", slug: "existing-org-access"},
        %{name: "Студия", time_zone: "Europe/Moscow"}
      )

    {:ok, access, _} = live(conn, "/admin/companies/#{org.id}?tab=access")
    render_change(form(access, "#operator-invite", %{"access_method" => "password"}))

    render_submit(
      form(access, "#operator-invite", %{
        "name" => "Владелец",
        "email" => "existing-org-owner@example.test",
        "password" => "initial owner password"
      })
    )

    assert has_element?(access, ".admin-tabs a[aria-current=page]", "Владельцы")
    refute has_element?(access, "#operator-invite")
    assert {:ok, nil} = Identity.owner_invitation(operator.id, org.id)

    assert {:error, :already_invited} =
             Identity.invite_first_owner(
               operator.id,
               org.id,
               "second-owner@example.test",
               "Другой"
             )
  end
end

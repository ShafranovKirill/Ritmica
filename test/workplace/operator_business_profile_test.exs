defmodule Ritmica.OperatorBusinessProfileTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures, only: [work_conn: 3, capture_workplace_mail: 0]
  alias Ritmica.Organizations.OwnerSetup
  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  for mode <- ["master", "pro"] do
    @mode mode
    test "operator provisions, completes and reopens #{@mode} business settings" do
      op = operator()
      conn = work_conn(op, "platform@example.test", "operator")
      {:ok, view, _} = live(conn, "/operator?owner_setup=1")

      {:error, {:live_redirect, %{to: path}}} =
        view
        |> form("#provision-owner", %{
          mode: @mode,
          owner_name: "Анна",
          name: "Студия",
          email: "studio@example.test",
          password: "example-password-for-test"
        })
        |> render_submit()

      {:ok, editor, _} = live(conn, path)

      attrs = %{"name" => "Студия", "phone" => "+74951234567", "email" => "office@example.test"}
      refute has_element?(editor, "#operator-business-profile [name=tax_id]")

      form(editor, "#operator-business-profile", attrs) |> render_submit()
      assert_patch(editor)
      assert has_element?(editor, "#organization-profile dd", "office@example.test")
      refute has_element?(editor, "#operator-business-profile")
      assert has_element?(editor, ".admin-tabs [aria-current=page]", "Основные данные")
      refute has_element?(editor, "h2", "Дальнейшая настройка")
      refute has_element?(editor, "h2", "Режим работы")

      org =
        path
        |> String.split("/")
        |> List.last()
        |> String.split("?")
        |> hd()
        |> String.to_integer()

      p = Repo.get!(OwnerSetup, org)
      assert p.email == "office@example.test"
      assert p.setup_step == :complete
      {:ok, party, _} = live(conn, "/operator/counterparties/#{p.counterparty_id}")

      refute has_element?(party, "#counterparty-form")

      assert has_element?(
               party,
               "#counterparty-drawer .detail-tabs [aria-current=page]",
               "Основные данные"
             )

      party |> element("#edit-party") |> render_click()

      assert form(party, "#counterparty-form", %{"name" => ""}) |> render_submit() =~
               "Заполните поле"

      assert has_element?(party, "#counterparty-drawer [name=name][aria-invalid=true]")
      refute has_element?(party, "#counterparty-form [name=country]")

      basic = %{
        "name" => "Анна",
        "director_last_name" => "Де Соуза",
        "director_first_name" => "Анна Мария"
      }

      form(party, "#counterparty-form", basic) |> render_submit()
      assert_patch(party, "/operator/counterparties/#{p.counterparty_id}?tab=data")
      assert has_element?(party, "#counterparty-drawer [data-toast-message]", "Сохранено.")
      refute has_element?(party, "#counterparty-form")
      assert has_element?(party, "#counterparty-drawer dd", "Де Соуза Анна Мария")

      party |> element("#counterparty-drawer-panel-tab-business") |> render_click()
      party |> element("#edit-party") |> render_click()
      refute has_element?(party, "#counterparty-drawer .detail-tabs")
      form(party, "#counterparty-form", %{"owner_kind" => "legal_entity"}) |> render_change()
      assert has_element?(party, "#counterparty-form [name=ogrn]")
      assert has_element?(party, "#counterparty-form [name=kpp]")
      refute has_element?(party, "#counterparty-form [name=ogrnip]")
      refute has_element?(party, "#field-tax_regime [data-value=patent]")
      refute has_element?(party, "#field-tax_regime [data-value=professional_income]")

      business = %{"owner_kind" => "legal_entity", "legal_name" => "ООО Студия"}

      assert form(party, "#counterparty-form", business) |> render_submit() =~ "Заполните поле"

      invalid = Map.merge(business, %{"tax_id" => "0123456789", "ogrn" => "18"})

      assert form(party, "#counterparty-form", invalid) |> render_submit() =~
               "Введите 13 цифр ОГРН."

      form(
        party,
        "#counterparty-form",
        Map.merge(business, %{"tax_id" => "0123456789", "ogrn" => "1234567890123"})
      )
      |> render_submit()

      assert_patch(party, "/operator/counterparties/#{p.counterparty_id}?tab=business")
      assert has_element?(party, "#counterparty-drawer [data-toast-message]", "Сохранено.")

      assert has_element?(party, "#counterparty-drawer dd", "ООО Студия")
      refute has_element?(party, "#counterparty-form")
      {:ok, reopened, _} = live(conn, "/operator/counterparties/#{p.counterparty_id}")
      assert has_element?(reopened, "#counterparty-drawer dd", "Де Соуза Анна Мария")
      refute has_element?(editor, "#operator-business-profile [name=mode]")

      assert {:error, :forbidden} =
               OwnerSetup.operator_save(account().id, org, p.setup_revision, attrs)

      assert {:error, {:stale, _}} = OwnerSetup.operator_save(op.id, org, 1, attrs)
      assert {:ok, branches} = Ritmica.Organizations.branches_for_operator(op.id, org)

      if @mode == "master" do
        assert length(branches) == 1

        editor |> element("#edit-operator-profile") |> render_click()
        refute has_element?(editor, "#operator-business-profile [name=mode]")

        form(editor, "#operator-business-profile", Map.put(attrs, "time_zone", "Asia/Omsk"))
        |> render_submit()

        assert_patch(editor)
        assert has_element?(editor, "#organization-profile dd", "Asia/Omsk")

        assert {:ok, [%{time_zone: "Asia/Omsk"}]} =
                 Ritmica.Organizations.branches_for_operator(op.id, org)
      else
        assert branches == []
      end

      {:ok, overview, _} = live(conn, "/operator/organizations/#{org}")
      {:ok, registry, _} = live(conn, "/operator")
      label = if @mode == "master", do: "Мастер", else: "Организация"
      assert has_element?(overview, "#organization-profile .work-hint", label)
      assert has_element?(registry, "#org-#{org} a.table-entity-link", "Студия")

      assert has_element?(
               registry,
               "#org-#{org} td:first-child .operator-organization-mode",
               label
             )

      assert has_element?(
               registry,
               "#settings-organization-#{org}[aria-label='Настройки организации «Студия»'][title='Настройки организации «Студия»']"
             )

      refute has_element?(registry, "#org-#{org} td:nth-child(3)")
      refute has_element?(registry, "#operator-organizations th", "Вид")
      refute has_element?(registry, "#operator-organizations th", "Действия")
      assert has_element?(registry, "#org-#{org} button", "Войти")

      assert has_element?(
               overview,
               "#operator-organization-picker [data-value='#{org}'][aria-selected=true]"
             )

      assert has_element?(overview, "#edit-operator-profile")
      refute has_element?(overview, "#operator-business-profile")
      overview |> element("#edit-operator-profile") |> render_click()
      overview |> element("#operator-business-profile a", "Отмена") |> render_click()
      refute has_element?(overview, "#operator-business-profile")
      branch_selector = ".admin-tabs a[href*='tab=branches']"
      assert has_element?(overview, branch_selector) == (@mode == "pro")
      refute has_element?(overview, ".admin-tabs a", "Обзор")
      assert has_element?(overview, ".admin-tabs a", "Сайт и запись")

      if @mode == "master" do
        {:ok, bookmark, _} = live(conn, "/operator/organizations/#{org}?tab=new_branch")
        refute has_element?(bookmark, "#operator-create-branch")
        assert has_element?(bookmark, ".admin-tabs [aria-current=page]", "Основные данные")
      end

      overview |> element(".admin-tabs a", "Владельцы") |> render_click()
      refute render(overview) =~ "0123456789"
      assert has_element?(overview, "#operator-owners td", "Анна")
    end
  end

  test "existing credentials grant access to two organizations from either card" do
    op = operator()
    conn = work_conn(op, "platform@example.test", "operator")
    {:ok, new, _} = live(conn, "/operator/counterparties?new=1")

    form(new, "#counterparty-form", %{
      name: "Анна",
      email: "existing@example.test",
      password: "example-password-for-test",
      owner_kind: "individual"
    })
    |> render_submit()

    party_path = assert_patch(new)
    id = party_path |> Path.basename() |> String.to_integer()
    assert has_element?(new, "#counterparty-drawer")
    refute has_element?(new, "#new-party-dialog")

    {:ok, first} =
      OwnerSetup.provision(
        op.id,
        "first",
        %{"mode" => "pro", "counterparty" => to_string(id), "name" => "Первая"},
        ""
      )

    {:ok, second} =
      OwnerSetup.provision(
        op.id,
        "second",
        %{"mode" => "pro", "name" => "Вторая", "email" => "other@example.test"},
        "example-password-for-test"
      )

    previous = Repo.get!(OwnerSetup, second).counterparty_id
    {:ok, directory, _} = live(conn, "/operator/counterparties")
    assert has_element?(directory, "#counterparty-#{id} td", "Первая")
    refute has_element?(directory, "#counterparty-#{id} td", "Физлицо")
    refute has_element?(directory, "#counterparty-#{id} td", "existing@example.test")
    assert has_element?(directory, "#view-counterparty-#{id}")
    assert has_element?(directory, "#edit-counterparty-#{id}")
    assert has_element?(directory, "#open-counterparty-#{id}[href='#{party_path}']")
    directory |> element("#open-counterparty-#{id}") |> render_click()
    assert_patch(directory, party_path)
    party = directory

    assert has_element?(
             party,
             "#counterparty-drawer .detail-tabs [aria-current=page]",
             "Основные данные"
           )

    refute has_element?(party, "#counterparty-form")
    assert has_element?(party, "#operator-counterparties")
    party |> element("#counterparty-drawer .detail-tabs a", "Организации") |> render_click()
    refute has_element?(party, "#counterparty-form")
    party |> element("#add-organization") |> render_click()

    assert form(party, "#assign-organization", %{organization: to_string(second)})
           |> render_submit()

    assert_patch(party, party_path <> "?tab=organizations")
    refute has_element?(party, "#organization-dialog")

    assert has_element?(
             party,
             "#counterparty-drawer [data-toast-message]",
             "Организация добавлена."
           )

    assert has_element?(party, ".admin-row", "Вторая")
    assert has_element?(party, "#counterparty-#{id} td", "Вторая")

    assert {:ok, orgs} = Ritmica.Organizations.list_for_account(id)
    assert Enum.sort(Enum.map(orgs, & &1.id)) == Enum.sort([first, second])
    assert {:ok, [_]} = Ritmica.Organizations.list_for_account(previous)
    {:ok, org, _} = live(conn, "/operator/organizations/#{second}?tab=owners")
    assert has_element?(org, ".admin-tabs a[aria-current=page]", "Владельцы")

    {:ok, first_view, _} =
      org
      |> render_change("switch-organization", %{"organization" => to_string(first)})
      |> follow_redirect(conn, "/operator/organizations/#{first}?tab=owners")

    assert has_element?(first_view, "h1", "Первая")

    assert has_element?(
             first_view,
             "#operator-organization-picker [data-value='#{first}'][aria-selected=true]"
           )

    assert has_element?(first_view, "#operator-owners td", "Анна")

    {:ok, org, _} =
      first_view
      |> render_change("switch-organization", %{"organization" => to_string(second)})
      |> follow_redirect(conn, "/operator/organizations/#{second}?tab=owners")

    assert has_element?(org, "h1", "Вторая")
    assert Repo.get!(OwnerSetup, second).counterparty_id == previous
    org |> element("button[phx-value-counterparty='#{previous}']") |> render_click()
    assert {:ok, []} = Ritmica.Organizations.list_for_account(previous)
    assert Repo.get!(OwnerSetup, second).setup_owner_id == id
    org |> element("#add-owner") |> render_click()
    refute has_element?(org, "#assign-party [value='#{id}']")
    form(org, "#assign-party", %{counterparty: to_string(previous)}) |> render_submit()
    assert has_element?(org, "button[phx-value-counterparty='#{previous}']")

    assert {:ok, _} =
             Ritmica.Workplace.password_login(
               "existing@example.test",
               "example-password-for-test",
               "staff"
             )

    assert {:error, :forbidden} = Ritmica.Counterparties.assign_owner(id, second, id)
    party |> element("button[phx-value-organization='#{second}']") |> render_click()
    refute has_element?(party, ".admin-row", "Вторая")
    assert has_element?(party, ".admin-row", "Первая")
    assert {:ok, [%{id: ^first}]} = Ritmica.Organizations.list_for_account(id)
    assert {:ok, _} = Ritmica.Counterparties.revoke(op.id, first, id)
    assert {:ok, []} = Ritmica.Organizations.list_for_account(id)
    assert {:ok, _} = Ritmica.Counterparties.assign_owner(op.id, first, previous)
    assert {:ok, %{setup_step: :profile}} = OwnerSetup.get(previous, first)
  end

  test "counterparty drawers retain the directory page across tabs and direct links" do
    op = operator()
    conn = work_conn(op, "platform@example.test", "operator")

    parties =
      for n <- 1..31 do
        account = account("Контрагент #{String.pad_leading(to_string(n), 2, "0")}")
        Repo.insert!(%Ritmica.Counterparties{account_id: account.id, owner_kind: "self_employed"})
        account
      end

    selected = List.last(parties)
    list_path = "/operator/counterparties?page=2"
    path = "/operator/counterparties/#{selected.id}?page=2"
    {:ok, view, _} = live(conn, list_path)
    refute has_element?(view, "#counterparty-drawer")
    assert has_element?(view, "#operator-counterparties tbody tr", selected.name)
    view |> element("#open-counterparty-#{selected.id}") |> render_click()
    assert_patch(view, path)

    assert has_element?(
             view,
             "#counterparty-drawer[data-return-focus='open-counterparty-#{selected.id}'][data-return-focus-fallback='new-party']"
           )

    assert has_element?(view, "#operator-counterparties tbody tr", selected.name)

    view |> element("#counterparty-drawer-panel-tab-organizations") |> render_click()
    assert_patch(view, path <> "&tab=organizations")
    view |> element("#add-organization") |> render_click()
    assert has_element?(view, "#organization-dialog")
    view |> element("#organization-dialog [data-group-close]") |> render_click()
    assert_patch(view, path <> "&tab=organizations")
    view |> element("#counterparty-drawer [data-group-close]") |> render_click()
    assert_patch(view, list_path)
    refute has_element?(view, "#counterparty-drawer")

    {:ok, bookmark, _} = live(conn, "/operator/counterparties/#{selected.id}")
    refute has_element?(bookmark, "#open-counterparty-#{selected.id}")
    assert has_element?(bookmark, "#counterparty-drawer[data-return-focus-fallback='new-party']")
    assert has_element?(bookmark, "#counterparty-drawer dd", selected.name)
    refute has_element?(bookmark, "#counterparty-form")
    bookmark |> element("#counterparty-drawer [data-group-close]") |> render_click()
    assert_patch(bookmark, "/operator/counterparties")

    for query <- ["page[]=2", "page[x]=2"] do
      {:ok, malformed, _} = live(conn, "/operator/counterparties?#{query}")
      assert has_element?(malformed, "#new-party[href='/operator/counterparties?new=1']")

      {:ok, malformed_bookmark, _} =
        live(conn, "/operator/counterparties/#{selected.id}?#{query}")

      assert has_element?(
               malformed_bookmark,
               "#counterparty-drawer [data-group-close][href='/operator/counterparties']"
             )
    end
  end

  test "counterparty filters and explicit actions preserve directory context" do
    op = operator()
    conn = work_conn(op, "platform@example.test", "operator")
    first = account("Иван Иванов")
    other = account("Анна Соколова")

    Repo.insert!(%Ritmica.Counterparties{
      account_id: first.id,
      owner_kind: "individual",
      phone: "+7 (999) 111-22-33"
    })

    Repo.insert!(%Ritmica.Counterparties{account_id: other.id, owner_kind: "sole_trader"})

    {:ok, org_id} =
      OwnerSetup.provision(
        op.id,
        "filter-org",
        %{
          "mode" => "pro",
          "name" => "Студия",
          "owner_name" => "Владелец",
          "email" => "filter-org@example.test"
        },
        "example-password-for-test"
      )

    {:ok, _} = Ritmica.Counterparties.assign_owner(op.id, org_id, first.id)

    {:ok, directory, _} = live(conn, "/operator/counterparties")
    assert has_element?(directory, "#operator-counterparties th", "Действия")
    refute has_element?(directory, "#operator-counterparties th", "Статус")

    directory
    |> form("#counterparty-filters", %{"q" => "9991112233", "organization" => to_string(org_id)})
    |> render_change()

    list_path = assert_patch(directory)

    assert URI.decode_query(URI.parse(list_path).query) == %{
             "q" => "9991112233",
             "organization" => to_string(org_id)
           }

    assert has_element?(directory, "#counterparty-#{first.id}")
    refute has_element?(directory, "#counterparty-#{other.id}")

    directory |> element("#view-counterparty-#{first.id}") |> render_click()

    assert has_element?(
             directory,
             "#counterparty-drawer[data-return-focus=view-counterparty-#{first.id}]"
           )

    refute has_element?(directory, "#counterparty-form")
    directory |> element("#counterparty-drawer [data-group-close]") |> render_click()
    assert_patch(directory, list_path)

    directory |> element("#edit-counterparty-#{first.id}") |> render_click()

    assert has_element?(
             directory,
             "#counterparty-drawer[data-return-focus=edit-counterparty-#{first.id}]"
           )

    assert has_element?(directory, "#counterparty-form [name=phone]")
    refute has_element?(directory, "#counterparty-drawer .detail-tabs")
    directory |> form("#counterparty-form", %{"name" => "Несохранённое имя"}) |> render_change()
    directory |> element("#counterparty-form a", "Отмена") |> render_click()
    refute has_element?(directory, "#counterparty-form")
    assert has_element?(directory, "#counterparty-drawer dd", "Иван Иванов")
    directory |> element("#counterparty-drawer [data-group-close]") |> render_click()
    assert_patch(directory, list_path)

    directory
    |> form("#counterparty-filters", %{"q" => "Соколова", "organization" => "unassigned"})
    |> render_change()

    assert has_element?(directory, "#counterparty-#{other.id}")
    refute has_element?(directory, "#counterparty-#{first.id}")
    directory |> element("#open-counterparty-#{other.id}") |> render_click()
    directory |> element("#counterparty-drawer-panel-tab-business") |> render_click()
    directory |> element("#edit-party") |> render_click()
    assert has_element?(directory, "#counterparty-form [name=ogrnip]")
    assert has_element?(directory, "#counterparty-form [name=tax_regime]")

    directory
    |> form("#counterparty-form", %{"tax_regime" => "professional_income"})
    |> render_change()

    refute has_element?(directory, "#counterparty-form [name=vat_mode]")

    directory
    |> form("#counterparty-form", %{
      "owner_kind" => "sole_trader",
      "tax_regime" => "professional_income",
      "ogrnip" => "123456789012345",
      "bank_bik" => "123456789"
    })
    |> render_submit()

    refute has_element?(directory, "#counterparty-form")
    assert has_element?(directory, "#counterparty-drawer dd", "123456789012345")
    assert has_element?(directory, "#counterparty-bank-view dd", "123456789")

    directory |> element("#counterparty-drawer-panel-tab-organizations") |> render_click()
    directory |> element("#add-organization") |> render_click()

    directory
    |> form("#assign-organization", %{organization: to_string(org_id)})
    |> render_submit()

    assert has_element?(directory, "#counterparty-drawer .admin-row", "Студия")
    refute has_element?(directory, "#counterparty-#{other.id}")
    directory |> element("#counterparty-drawer [data-group-close]") |> render_click()
    assert has_element?(directory, "p[role=status]", "По вашему запросу ничего не найдено.")
  end
end

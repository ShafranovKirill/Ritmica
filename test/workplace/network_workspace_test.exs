defmodule Ritmica.NetworkWorkspaceTest do
  use Ritmica.DataCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.TestFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.{Identity, Organizations, Workplace}
  alias Ritmica.Organizations.OwnerSetup
  alias RitmicaWeb.{FinanceNavigation, JournalPaths, NetworkWorkspace, StudioNavigation}
  alias RitmicaWeb.StudioLive.BranchSection

  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  test "the header and sidebar open the same branch form and a validation error preserves input" do
    s = provisioned_business("branch-dialog-entry")
    conn = staff_conn(s.owner, "branch-dialog-entry@example.test")
    path = NetworkWorkspace.path(s.org.id, :branches, s.branch.id)
    {:ok, header, _} = live(conn, path)

    header |> element("#add_branch-trigger") |> render_click()

    assert has_element?(
             header,
             "#branch-create-dialog[data-return-focus=add_branch-trigger] #editor-branch-new"
           )

    assert [{_, _, _}] =
             header
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("#branch-create-dialog form")
             |> LazyHTML.to_tree()

    {:ok, journal, _} = live(conn, JournalPaths.journal_path(s.org.id, s.branch.id, %{}))

    assert {:ok, sidebar, _} =
             journal
             |> element("#work-branch-menu a[aria-label='Добавить локацию']")
             |> render_click()
             |> follow_redirect(conn)

    assert has_element?(
             sidebar,
             "#branch-create-dialog[data-return-focus=sidebar-add-branch] #editor-branch-new"
           )

    assert [{_, _, _}] =
             sidebar
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("#branch-create-dialog form")
             |> LazyHTML.to_tree()

    sidebar
    |> form("#editor-branch-new", %{name: " ", address: "Садовая 42"})
    |> render_submit()

    assert has_element?(sidebar, "#editor-branch-new input[name=name][aria-invalid=true]")
    assert has_element?(sidebar, "#editor-branch-new input[name=address][value='Садовая 42']")

    sidebar |> form("#editor-branch-new", name: "Локация на Садовой") |> render_submit()
    {:ok, reopened, _} = live(conn, path)
    assert has_element?(reopened, ".studio-branch-list strong", "Локация на Садовой")

    prefix = Ritmica.OrganizationStorage.studio_prefix(s.org.id)

    assert %{address: "Садовая 42"} =
             Repo.get_by!(Organizations.Branch, [name: "Локация на Садовой"], prefix: prefix)
  end

  test "application templates and scripts use the shared dropdown component" do
    source_files =
      Path.wildcard("lib/ritmica_web/**/*.{ex,heex}") ++
        Path.wildcard("assets/**/*.js") ++
        (Path.wildcard("priv/static/**/*.js") -- Path.wildcard("priv/static/vendor/**/*.js"))

    native_dropdown =
      ~r/<(?:select|datalist)\b|(?:createElement|node)\s*\(\s*["'](?:select|datalist)["']/i

    for path <- source_files, "node_modules" not in Path.split(path) do
      refute File.read!(path) =~ native_dropdown,
             "Use RitmicaWeb.SelectField for dropdowns in #{path}"
    end
  end

  test "the company profile links to the selected location for users with the right to edit it" do
    s = provisioned_business("company-profile-scope")
    other = add_branch(s, String.duplicate("Длинное название ", 7))
    path = NetworkWorkspace.path(s.org.id, "settings/profile", other.id)
    owner_conn = staff_conn(s.owner, "company-profile-owner@example.test")
    {:ok, owner, _} = live(owner_conn, path)

    assert has_element?(owner, "#company-name-scope", "Клиенты увидят его в онлайн-записи")

    assert has_element?(
             owner,
             ~s(#editor-organization-new input[name=name][aria-describedby="company-name-scope"])
           )

    assert has_element?(owner, "#owner-permanent-address-#{s.org.id} input[readonly]")
    assert has_element?(owner, "#company-contact-settings", other.name)

    assert {:ok, location, _} =
             owner
             |> element("#company-contact-settings")
             |> render_click()
             |> follow_redirect(owner_conn)

    assert has_element?(location, "#editor-branch-#{other.id} input[name=phone]")
    refute has_element?(location, "#owner-permanent-address-#{s.org.id}")

    admin = account("Company profile admin")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    admin_conn = staff_conn(admin, "company-profile-admin@example.test")
    allowed_path = NetworkWorkspace.path(s.org.id, "settings/profile", s.branch.id)

    assert {:ok, :admin} =
             Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"edit_organization" => true},
               :any
             )

    {:ok, restricted, _} = live(admin_conn, allowed_path)
    assert has_element?(restricted, "#editor-organization-new input[name=name]")
    refute has_element?(restricted, "#company-contact-settings")
    refute has_element?(restricted, "#owner-permanent-address-#{s.org.id}")

    assert {:ok, :admin} =
             Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"edit_organization" => true, "edit_branch" => true},
               :any
             )

    {:ok, scoped, _} = live(admin_conn, allowed_path)
    scoped_settings = StudioNavigation.path(s.org.id, "branches", s.branch.id)
    assert has_element?(scoped, ~s(#company-contact-settings[href="#{scoped_settings}"]))
    refute has_element?(scoped, "#company-contact-settings", other.name)
  end

  test "the location list shows editable locations and links to the journal only within the working assignment" do
    s = provisioned_business("branch-directory-scope")
    other = add_branch(s)

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, other.id, %{address: "Садовая 42"})

    admin = account("Location settings admin")
    grant(s.owner, s.org, admin, :admin, [s.branch])

    assert {:ok, :admin} =
             Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"manage_branches" => true, "journal" => true},
               :any
             )

    conn = staff_conn(admin, "branch-directory-admin@example.test")
    {:ok, directory, _} = live(conn, NetworkWorkspace.path(s.org.id, :branches, s.branch.id))
    working_row = "#branch-directory-row-#{s.branch.id}"
    other_row = "#branch-directory-row-#{other.id}"
    working_journal = JournalPaths.journal_path(s.org.id, s.branch.id, %{})

    assert has_element?(directory, working_row, "Текущая локация")
    assert has_element?(directory, ~s(#{working_row} a[href="#{working_journal}"]), "В журнал")
    assert has_element?(directory, other_row, "Садовая 42")
    assert has_element?(directory, other_row, other.time_zone)
    refute has_element?(directory, "#{other_row} a", "В журнал")
    assert has_element?(directory, "#{other_row} #spaces-trigger-#{other.id}", "1 пространство")

    directory |> element("#spaces-trigger-#{other.id}") |> render_click()
    assert has_element?(directory, "#detail-branch-#{other.id} #editor-spaces-#{other.id}")
    refute has_element?(directory, "#editor-spaces-#{s.branch.id}")
  end

  test "the empty location list offers one entry to the location form" do
    email = "empty-location-list@example.test"
    password = "Example-setup-12345"
    setup = %{"mode" => "pro", "email" => email, "name" => "Новая студия"}

    assert {:ok, org_id} =
             OwnerSetup.provision(operator().id, "empty-location-list", setup, password)

    owner = Repo.get!(OwnerSetup, org_id).setup_owner_id
    assert {:ok, %{setup_revision: revision}} = OwnerSetup.get(owner, org_id)

    profile = %{
      "name" => "Новая студия",
      "owner_kind" => "legal_entity",
      "tax_id" => "1234567890"
    }

    assert {:ok, %{setup_step: :complete}} = OwnerSetup.finish(owner, org_id, revision, profile)

    assert {:ok, token} = Workplace.password_login(email, password, "staff")
    conn = Plug.Test.init_test_session(build_conn(), %{"workplace_staff" => token})
    {:ok, directory, html} = live(conn, NetworkWorkspace.path(org_id, :branches, nil))

    assert has_element?(directory, "main .work-empty", "Нет доступных локаций.")
    refute has_element?(directory, ".studio-branch-list > li")

    assert html
           |> LazyHTML.from_fragment()
           |> LazyHTML.query(".admin-page-heading > .admin-actions a[aria-haspopup=dialog]")
           |> LazyHTML.attribute("id") == ["add_branch-trigger"]

    directory |> element("#add_branch-trigger") |> render_click()
    assert has_element?(directory, "#branch-create-dialog #editor-branch-new")
  end

  test "a large location list preserves long names and renders each location link once" do
    branches =
      for id <- 1..80 do
        %{
          id: id,
          name: String.duplicate("ОченьДлинноеНазвание", 7) <> " #{id}",
          address: "Садовая 42",
          time_zone: "Europe/Moscow",
          active_space_count: 1
        }
      end

    org_id = 1
    current = hd(branches)

    data = %{
      org: %{id: org_id, role: :owner, mode: :pro},
      section: "branches",
      action: :network_branches,
      branch: current,
      branches: branches,
      working_branches: branches
    }

    html =
      render_component(&BranchSection.section/1,
        data: data,
        context: %{},
        params: %{},
        mode: :network_branches
      )
      |> LazyHTML.from_fragment()

    assert html |> LazyHTML.query(".studio-branch-list > li") |> LazyHTML.attribute("id") ==
             Enum.map(branches, &"branch-directory-row-#{&1.id}")

    names = LazyHTML.query(html, ".studio-branch-summary .table-entity-link")
    assert Enum.map(names, &LazyHTML.text/1) == Enum.map(branches, & &1.name)

    assert LazyHTML.attribute(names, "href") ==
             Enum.map(branches, fn branch ->
               NetworkWorkspace.path(org_id, :branches, current.id, %{"branch_info" => branch.id})
             end)

    assert html |> LazyHTML.query("a[id^=spaces-trigger-]") |> LazyHTML.attribute("href") ==
             Enum.map(branches, fn branch ->
               NetworkWorkspace.path(org_id, :branches, current.id, %{"edit_branch" => branch.id}) <>
                 "&panel=spaces"
             end)
  end

  test "workspace targets preserve the source while the network report is scoped independently" do
    operator = operator()
    a = business(operator, "first-network")
    b = business(operator, "second-network", a.owner)
    second = add_branch(a)
    a_id = a.org.id
    b_id = b.org.id

    assert {:ok, _} = Organizations.set_blocks(operator.id, a_id, [:reports_and_payroll])
    conn = staff_conn(a.owner, "network-owner@example.test")
    journal = JournalPaths.journal_path(a_id, second.id, %{})

    filtered_journal =
      JournalPaths.journal_path(a_id, second.id, %{"day" => ~D[2026-03-10], "view" => "list"})

    overview = NetworkWorkspace.path(a_id, :overview, second.id)
    directory = NetworkWorkspace.path(b_id, :branches, nil)
    other_journal = JournalPaths.journal_path(b_id, b.branch.id, %{})

    assert {:ok, branch, _} = live(conn, filtered_journal)
    assert has_element?(branch, ~s(#work-branch-menu a[aria-label="Добавить локацию"]))

    assert has_element?(branch, ~s([data-workspace-panel="branches"] h2), a.org.name)
    assert has_element?(branch, ~s(button[data-workspace-show="organizations"]), "Сменить")
    settings = StudioNavigation.path(a_id, :settings_index, second.id)

    settings_entry =
      element(branch, "#work-sidebar-nav a[href='#{overview}']", "Сводная аналитика")

    refute has_element?(branch, "#work-branch-menu a[href='#{settings}']")

    assert has_element?(branch, "#work-branch-menu a[href='#{filtered_journal}']", second.name)
    refute has_element?(branch, "#work-branch-menu [data-workspace-option='#{b.branch.id}']")

    assert has_element?(
             branch,
             ~s([data-workspace-panel="organizations"][hidden] a[href='#{other_journal}']),
             b.org.name
           )

    assert has_element?(
             branch,
             ~s(button[data-workspace-organization="#{a_id}"][aria-current="true"]),
             a.org.name
           )

    assert has_element?(branch, ~s(button[data-workspace-show="branches"]), "Назад")
    refute has_element?(branch, "#work-branch-menu a[href='/admin']")
    render_click(settings_entry)
    assert_redirect(branch, overview)
    assert {:ok, report, _} = live(conn, overview)
    assert has_element?(report, "header h1", "Сводка")
    today = RitmicaWeb.ReportWorkspace.local_today(a.branch) |> Date.to_iso8601()
    assert has_element?(report, "#today-dashboard", "Сегодня")
    refute has_element?(report, "#report-period")
    assert has_element?(report, ~s(#today-branches a[href*="day=#{today}"]))
    refute has_element?(report, "header a[href='#{journal}']")
    assert has_element?(report, "#work-branch-menu a[href='#{journal}']", second.name)

    assert has_element?(
             report,
             "#work-sidebar-nav a[href='#{settings}']",
             "Настройки"
           )

    assert has_element?(report, "#report-network tbody tr", a.branch.name)
    assert has_element?(report, "#report-network tbody tr", second.name)
    assert has_element?(report, "#today-metrics", "Нет данных")
    assert has_element?(report, "ritmica-calendar")

    foreign_filter =
      NetworkWorkspace.path(a_id, :overview, second.id, %{"branches" => [b.branch.id]})

    assert {:ok, invalid, _} = live(conn, foreign_filter)
    assert has_element?(invalid, "#today-branches", second.name)
    refute has_element?(invalid, ~s(#today-branches a[href*="/locations/#{b.branch.id}/journal"]))

    foreign_source = NetworkWorkspace.path(a_id, :overview, b.branch.id)
    assert {:ok, safe, _} = live(conn, foreign_source)
    refute has_element?(safe, "header a[href='/panel/companies/#{a_id}']")
    assert has_element?(safe, "#report-network tbody tr", second.name)

    assert {:ok, _} =
             Organizations.update_branch(a.owner.id, b_id, b.branch.id, %{
               time_zone: "Asia/Yekaterinburg"
             })

    assert {:ok, picker, _} = live(conn, directory)
    refute has_element?(picker, "#report-results")

    refute has_element?(picker, "#work-branch-menu a", "Настройки компании")

    refute has_element?(picker, "#work-sidebar-nav a", "Сводка")
    refute has_element?(picker, "#work-sidebar-nav summary", "Лояльность")

    assert has_element?(
             picker,
             "main a[href='#{JournalPaths.journal_path(b_id, b.branch.id, %{})}']"
           )

    assert {:error, {_, %{to: ^other_journal}}} =
             live(conn, StudioNavigation.network_path(b_id, nil))

    fallback = NetworkWorkspace.path(b_id, :branches, b.branch.id)

    assert {:error, {_, %{to: ^fallback}}} =
             live(conn, NetworkWorkspace.path(b_id, :overview, nil))

    assert {:ok, denied, _} = live(conn, FinanceNavigation.catalog_path(b_id, "pass", nil))
    refute has_element?(denied, "#finance-open-type")

    refute has_element?(picker, "#editor-branch-new")
    render_click(element(picker, "#add_branch-trigger"))
    assert has_element?(picker, "dialog #editor-branch-new")

    assert has_element?(
             picker,
             "[data-field-name=time_zone] [aria-selected=true]",
             "GMT+05:00 (Екатеринбург)"
           )

    render_click(element(picker, "button", "Все часовые пояса"))

    assert has_element?(
             picker,
             "[data-field-name=time_zone] [data-value='Australia/Eucla']",
             "GMT+08:45"
           )

    assert render_submit(form(picker, "#editor-branch-new", %{name: "", time_zone: "UTC"})) =~
             "aria-invalid"

    logo =
      "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACAQMAAABIeJ9nAAAAA1BMVEXVsJVImANyAAAADElEQVQI12NgYGAAAAAEAAEnNCcKAAAAAElFTkSuQmCC"

    description =
      ~s(tiptap:{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"Описание"}]}]})

    assert has_element?(picker, "dialog [phx-hook=StaffDescription]")
    assert has_element?(picker, "dialog [phx-hook=ImageAttachment]")

    render_submit(
      form(picker, "#editor-branch-new", %{
        name: "New branch",
        address: "Невский, 5",
        time_zone: "Australia/Eucla",
        phone: "8 (912) 112-21-23"
      }),
      %{"logo_data" => logo, "description" => description}
    )

    assert {:ok, branches} = Organizations.list_branches(a.owner.id, b_id)
    created = Enum.find(branches, &(&1.name == "New branch"))
    assert created.time_zone == "Australia/Eucla"
    assert created.address == "Невский, 5"
    assert created.phone == "+79121122123"

    assert {:ok, %{logo_data: ^logo, description: ^description}} =
             Organizations.get_branch(a.owner.id, b_id, created.id)

    assert {:ok, settings, _} = live(conn, StudioNavigation.path(b_id, "branches", created.id))
    assert has_element?(settings, "input[name=logo_data][value='#{logo}']")

    render_submit(form(settings, "#editor-branch-#{created.id}"), %{
      "logo_data" => "",
      "description" => ""
    })

    assert {:ok, %{logo_data: nil, description: nil, phone: "+79121122123"}} =
             Organizations.get_branch(a.owner.id, b_id, created.id)

    assert has_element?(
             picker,
             "main a[href='#{JournalPaths.journal_path(b_id, created.id, %{})}']",
             "В журнал"
           )

    refute has_element?(picker, "#branch-create-dialog")
    assert has_element?(picker, "main li strong", created.name)
    assert has_element?(picker, "[role=status]", "Сохранено.")
  end

  test "organization navigation orders sections and moves branches and connections into settings" do
    operator = operator()
    studio = business(operator, "organization-navigation", operator())
    org = studio.org.id
    branch = studio.branch.id

    assert {:ok, _} =
             Organizations.set_blocks(operator.id, org, [
               :reports_and_payroll,
               :advertising,
               :online_booking,
               :passes_and_gift_cards,
               :crm
             ])

    conn = staff_conn(studio.owner, "organization-navigation@example.test")
    settings_path = NetworkWorkspace.path(org, :settings, branch)
    branches_path = NetworkWorkspace.path(org, :branches, branch)
    profile_path = NetworkWorkspace.path(org, "settings/profile", branch)
    connections_path = RitmicaWeb.GrowthNavigation.path(org, :connections, branch)
    records_path = NetworkWorkspace.path(org, :records, branch)
    {:ok, settings, _} = live(conn, settings_path)
    sidebar = "#work-sidebar-nav"

    assert has_element?(
             settings,
             "#{sidebar} > .work-nav-group:nth-last-child(2) .work-nav-label",
             "Компания"
           )

    assert has_element?(
             settings,
             "#{sidebar} > .work-nav-group:last-child .work-nav-label",
             "Настройки"
           )

    refute has_element?(settings, sidebar, "Расчёт зарплат")
    refute has_element?(settings, "#branch-settings-tabs")
    refute has_element?(settings, "#booking-languages")
    languages = StudioNavigation.path(org, "languages", branch, %{"via" => "settings"})
    assert has_element?(settings, ~s(.studio-settings-card a[href="#{languages}"]), "Языки")
    {:ok, language_page, _} = live(conn, languages)
    assert has_element?(language_page, "#settings-section-nav a[aria-current=page]", "Языки")
    assert has_element?(language_page, "#booking-languages", "Русский включён всегда.")
    assert has_element?(language_page, "#booking-languages [role=switch][aria-checked=false]")
    assert has_element?(settings, "main .studio-settings-card", "Команда")
    assert has_element?(settings, "main .studio-settings-card", "История изменений")
    refute has_element?(settings, "#{sidebar} a", "Общие услуги")
    refute has_element?(settings, "#{sidebar} a", "Общие акции")

    for {group, labels} <- [
          {"Компания", ["Сводная аналитика", "Клиенты", "Реестр записей"]},
          {"Продвижение",
           ["Онлайн-запись", "Сайт", "Приложение", "Источники и расходы", "Конверсии"]}
        ],
        {label, index} <- Enum.with_index(labels, 1) do
      assert has_element?(
               settings,
               ~s|#{sidebar} [aria-label="#{group}"] .work-nav-children > a:nth-child(#{index})|,
               label
             )
    end

    for {path, label} <- [
          {profile_path, "Профиль компании"},
          {branches_path, "Локации"},
          {connections_path, "Рекламные подключения"}
        ] do
      assert has_element?(
               settings,
               ~s(main .studio-settings-grid a[href="#{path}"]),
               label
             )

      refute has_element?(settings, ~s(#{sidebar} a[href="#{path}"]))
      {:ok, detail, _} = live(conn, path)

      if path == connections_path do
        assert has_element?(detail, "header h1", "Настройки интеграций")

        assert has_element?(
                 detail,
                 "#branch-settings-tabs a:only-child[aria-current=page]",
                 label
               )
      else
        assert has_element?(detail, "header h1", "Настройки компании")
        assert has_element?(detail, "#branch-settings-tabs a[aria-current=page]", label)
      end

      assert has_element?(
               detail,
               ~s(#{sidebar} a[aria-current=page][href="#{StudioNavigation.path(org, :settings_index, branch)}"]),
               "Настройки"
             )
    end

    assert {:ok, _} = Organizations.set_blocks(operator.id, org, [])
    {:ok, records, _} = live(conn, records_path)
    analytics = ~s(#{sidebar} [aria-label="Компания"] .work-nav-children)
    customers_path = NetworkWorkspace.path(org, :customers, branch)

    assert has_element?(
             records,
             analytics <> ~s| > a:first-child[href="#{customers_path}"]|,
             "Клиенты"
           )

    assert has_element?(
             records,
             analytics <> ~s| > a:nth-child(2)[aria-current=page]|,
             "Реестр записей"
           )

    refute has_element?(records, analytics <> " > a:nth-child(3)")
    {:ok, customers, _} = live(conn, customers_path)
    assert has_element?(customers, analytics <> " > a:first-child[aria-current=page]", "Клиенты")

    {:ok, disabled, _} = live(conn, settings_path)
    refute has_element?(disabled, "main .studio-settings-grid a", "Рекламные подключения")
    refute has_element?(disabled, "main .studio-settings-grid a", "Языки")

    {:ok, summary, _} =
      disabled
      |> element("#work-sidebar-nav a", "Онлайн-запись")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(
             summary,
             "#booking-readiness-title",
             "Онлайн-запись отключена для компании"
           )

    refute has_element?(
             summary,
             "#configure-booking, #location-visible, #publication-settings, #settings-section-nav"
           )
  end

  test "organization navigation preserves settings rules for masters and admins" do
    operator = operator()
    master = business(operator, "navigation-master", account("Master owner"), :master)
    master_conn = staff_conn(master.owner, "navigation-master@example.test")

    {:ok, settings, _} =
      live(master_conn, NetworkWorkspace.path(master.org.id, :settings, master.branch.id))

    assert has_element?(
             settings,
             "main .studio-settings-grid a",
             "Профиль компании"
           )

    refute has_element?(settings, "main .studio-settings-grid a", "Локации")

    assert has_element?(
             settings,
             "main .studio-settings-card a:only-of-type",
             "Сотрудники"
           )

    studio = business(operator, "navigation-catalog-admin")
    admin = operator()
    grant(studio.owner, studio.org, admin, :admin, [], all_branches: true)

    assert {:ok, _} =
             Organizations.set_blocks(operator.id, studio.org.id, [:online_booking, :advertising])

    assert {:ok, :admin} =
             Identity.update_role(
               operator.id,
               studio.org.id,
               :admin,
               %{"network_catalog" => true, "publication" => true},
               :any
             )

    conn = staff_conn(admin, "navigation-catalog-admin@example.test")

    {:ok, catalog, _} =
      live(conn, NetworkWorkspace.path(studio.org.id, :services, studio.branch.id))

    sidebar = "#work-sidebar-nav"

    assert has_element?(
             catalog,
             ~s(#{sidebar} [aria-label="Услуги"] a[aria-current=page]),
             "Общие услуги"
           )

    assert has_element?(
             catalog,
             ~s(#{sidebar} [aria-label="Продвижение"] .work-nav-children > a:only-child),
             "Онлайн-запись"
           )

    refute has_element?(catalog, ~s(#{sidebar} [aria-label="Команда"]))
    refute has_element?(catalog, ~s(#{sidebar} [aria-label="Компания"]))
    assert has_element?(catalog, ~s(#{sidebar} [aria-label="Настройки"]))

    {:ok, policy_settings, _} =
      live(conn, NetworkWorkspace.path(studio.org.id, :settings, studio.branch.id))

    assert has_element?(policy_settings, "main .studio-settings-grid a", "Роли и права доступа")
    refute has_element?(policy_settings, "main .studio-settings-grid a", "Локации")

    policy_settings |> form("#settings-search", q: "Профиль компании") |> render_change()
    assert_patch(policy_settings)
    assert has_element?(policy_settings, "main .work-empty", "Настройки не найдены")
    refute has_element?(policy_settings, "#setting-network_profile")
  end

  test "settings search keeps the allowed results in the working location" do
    operator = operator()
    studio = business(operator, "settings-search")
    first = studio.branch.id
    second = add_branch(studio, "Second location")
    org = studio.org.id

    assert {:ok, _} =
             Organizations.set_blocks(operator.id, org, [:online_booking, :payments, :crm])

    conn = staff_conn(studio.owner, "settings-search@example.test")
    settings_path = StudioNavigation.path(org, :settings_index, second.id)
    {:ok, settings, _} = live(conn, settings_path)
    assert has_element?(settings, ".settings-overview-scope", second.name)

    for {query, results} <- [
          {"Где принимаю", ["branches"]},
          {"ВОЗВРАТ", ["network_payments"]},
          {"sms", ["notification_rules", "campaign_channels"]}
        ] do
      settings |> form("#settings-search", q: query) |> render_change()
      target = assert_patch(settings)

      assert URI.decode_query(URI.parse(target).query) == %{
               "branch" => "#{second.id}",
               "q" => query
             }

      {:ok, reopened, _} = live(conn, target)
      assert has_element?(reopened, "#settings-query[value='#{query}']")

      for result <- results do
        assert has_element?(reopened, "#setting-#{result}[href*='branch=#{second.id}']")
      end

      assert render(reopened)
             |> LazyHTML.from_fragment()
             |> LazyHTML.query(".settings-overview-grid a")
             |> Enum.count() ==
               length(results)
    end

    assert has_element?(settings, "#setting-notification_rules", "сообщения о событиях записи")
    assert has_element?(settings, "#setting-campaign_channels", "каналы для кампаний")

    {:ok, notifications, _} =
      settings
      |> element("#setting-notification_rules")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(
             notifications,
             "#settings-section-nav a[aria-current=page]",
             "Каналы и события"
           )

    assert has_element?(notifications, "#settings-section-nav a", "Маркетинговые рассылки")
    refute has_element?(notifications, "#branch-settings-tabs")

    {:ok, settings, _} =
      live(conn, StudioNavigation.path(org, :settings_index, second.id, %{"q" => "sms"}))

    assert has_element?(settings, "#settings-query[value=sms]")
    assert has_element?(settings, "#setting-notification_rules")
    settings |> form("#settings-search", q: "Нет такого раздела") |> render_submit()
    assert_patch(settings)
    assert has_element?(settings, "main .work-empty", "Настройки не найдены")
    refute has_element?(settings, ".settings-overview-grid")
    settings |> element("main .work-empty a", "Сбросить") |> render_click()
    assert_patch(settings, settings_path)
    assert has_element?(settings, "#booking-settings-page")

    render_patch(settings, StudioNavigation.path(org, :settings_index, first))
    refute has_element?(settings, ".settings-overview-scope", second.name)
    assert has_element?(settings, "#booking-settings-page[href*='branch=#{first}']")
  end

  test "a branch administrator cannot enter or write to the network after following a direct link" do
    operator = operator()
    studio = business(operator, "restricted-network")
    second = add_branch(studio)
    admin = account("Administrator")
    grant(studio.owner, studio.org, admin, :admin, [studio.branch])
    assert {:ok, _} = Organizations.set_blocks(operator.id, studio.org.id, [:reports_and_payroll])
    conn = staff_conn(admin, "network-admin@example.test")
    journal = JournalPaths.journal_path(studio.org.id, studio.branch.id, %{})

    assert {:ok, branch, _} = live(conn, journal)
    refute has_element?(branch, "#work-branch-menu a", second.name)
    refute has_element?(branch, "#work-branch-menu [data-workspace-network]")
    refute has_element?(branch, "#work-branch-menu [data-workspace-show]")
    refute has_element?(branch, "#work-branch-menu a[href='/admin']")

    assert {:ok, denied, _} =
             live(conn, NetworkWorkspace.path(studio.org.id, :overview, studio.branch.id))

    refute has_element?(denied, "#report-results")

    assert render_submit(denied, "filters", %{"branches" => [to_string(second.id)]}) =~
             "Раздел или локация недоступны."

    assert {:ok, restricted, _} =
             live(conn, NetworkWorkspace.path(studio.org.id, :branches, studio.branch.id))

    refute has_element?(restricted, "#editor-branch-new")
    render_submit(restricted, "save", %{"name" => "Unauthorized", "time_zone" => "UTC"})
    assert {:ok, [_, _]} = Organizations.list_branches(studio.owner.id, studio.org.id)

    other = business(operator, "still-authorized")
    grant(other.owner, other.org, admin, :admin, [other.branch])
    other_journal = JournalPaths.journal_path(other.org.id, other.branch.id, %{})
    assert {:ok, other_view, _} = live(conn, other_journal)

    assert has_element?(
             other_view,
             "#work-branch-menu [data-workspace-organization]",
             studio.org.name
           )

    refute has_element?(
             other_view,
             "#work-branch-menu [data-workspace-option='#{studio.branch.id}']"
           )

    assert {:ok, _} = Identity.revoke_member(studio.owner.id, studio.org.id, admin.id)
    refute has_element?(branch, "#work-branch-menu [data-workspace-option]")
  end
end

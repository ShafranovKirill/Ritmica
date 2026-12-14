defmodule RitmicaWeb.WorkplaceSidebar do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  alias Ritmica.Organizations

  alias RitmicaWeb.{
    DayOverviewLive,
    FinanceLive,
    ServiceNavigation,
    GroupsLive,
    GrowthLive,
    NetworkWorkspace,
    OperationsLive,
    PublicationLive,
    ReportWorkspace,
    StudioLive,
    WorkplaceLayout,
    WorkplaceScope
  }

  attr(:actor, :integer, required: true)
  attr(:work_token, :any, default: nil)
  attr(:performers, :any, default: nil)
  attr(:selected_staff, :list, default: [])
  attr(:organization, :any, default: nil)
  attr(:branch, :any, default: nil)
  attr(:branches, :list, default: [])
  attr(:section, :any, required: true)
  attr(:panel_section, :any, default: nil)
  attr(:journal_context, :map, default: %{})
  attr(:calendar_path, :string, default: nil)
  attr(:week_start, :any, default: nil)
  attr(:day, :any, default: nil)
  attr(:exchange, :boolean, default: false)
  attr(:network, :boolean, default: false)
  attr(:operator, :boolean, default: false)
  attr(:registry_paths, :map, default: %{})
  attr(:report_params, :map, default: %{})

  def sidebar(assigns) do
    ~H"""
    <%= if @branch && @organization && !@operator && !@network do %>
      <.live_component module={RitmicaWeb.BranchPanelLive} id="branch-panel-live" {assigns} />
    <% else %>
      <.sidebar_contents {assigns} />
    <% end %>
    """
  end

  def sidebar_contents(assigns) do
    assigns =
      assigns
      |> assign(:home, if(assigns.operator, do: "/operator", else: "/admin"))
      |> assign(
        :workspace_name,
        if(assigns.network && assigns.organization,
          do: gettext("Организация, %{name}", name: assigns.organization.name),
          else:
            if(assigns.branch,
              do: gettext("Филиал, %{name}", name: assigns.branch.name),
              else: gettext("Выбор филиала")
            )
        )
      )
      |> assign(
        :operator_visit,
        assigns.organization && !assigns.operator &&
          Ritmica.Workplace.operator_visit(assigns.actor)
      )
      |> assign(:groups, nav_groups(assigns))
      |> assign(:current, current_section(assigns))
      |> assign(:calendar_date, calendar_date(assigns))
      |> assign(:choices, workspace_choices(assigns))

    assigns =
      assigns
      |> assign(:panel, panel_data(assigns))
      |> assign(:schedule_group, pro_schedule_group(assigns))

    ~H"""
    <aside id="workplace-sidebar" phx-hook="WorkspaceSwitcher" class="work-sidebar" aria-label={gettext("Боковая панель")}
      data-panel-current={@panel && @panel.current}
      data-panel-enabled={@panel && to_string(@panel.prefs.enabled)}
      data-workspace-actor={if @organization, do: @actor}
      data-workspace-org={@organization && @organization.id}
      data-workspace-branch={if !@network && @branch, do: @branch.id}>
      <div class="work-sidebar-brand">
        <SaladUI.Button.button :if={@organization} type="button" class="work-branch-trigger"
          {%{popovertarget: "work-branch-menu"}} aria-controls="work-branch-menu" aria-expanded="false"
          aria-label={gettext("Выбор рабочего пространства, %{name}", name: @workspace_name)}>
          <img src="/work-assets/brand/ritmica-graphite.svg" alt="" width="32" height="32" />
          <span class="work-nav-label">
            {if @network, do: @organization.name, else: (@branch && @branch.name) || @workspace_name}
          </span>
          <.icon name="chevrons-up-down" />
        </SaladUI.Button.button>
        <.link :if={!@organization} navigate={@home} class="work-brand" aria-label="Ritmica">
          <img :if={@operator} src="/work-assets/brand/ritmica-graphite-wordmark.svg" alt="" width="137" height="32" />
          <img :if={!@operator} src="/work-assets/brand/ritmica-graphite.svg" alt="" width="32" height="32" />
        </.link>
        <SaladUI.Button.button type="button" variant="outline" class="work-sidebar-toggle work-menu-toggle" data-sidebar-toggle aria-controls="work-sidebar-nav"
          aria-label={gettext("Развернуть или свернуть меню")} aria-expanded="false" data-tooltip={gettext("Развернуть или свернуть меню")}>
          <.icon name="panel-left" />
        </SaladUI.Button.button>
      </div>
      <div :if={@organization} id="work-branch-menu" class="work-branch-menu" popover="auto"
        aria-label={gettext("Организации и филиалы")}>
        <div data-workspace-panel="branches">
          <div class="work-organization-summary">
            <h2 class="work-organization-name">{@organization.name}</h2>
            <SaladUI.Button.button :if={@choices.others != []} type="button" class="work-organization-switch"
              data-workspace-show="organizations" aria-label={gettext("Сменить организацию")}>
              <.icon name="refresh-cw" /><span>{gettext("Сменить")}</span>
            </SaladUI.Button.button>
            <.link :if={@organization.role == :owner || Ritmica.Permissions.available?(@organization,:network_catalog) || PublicationLive.enabled?(@organization)}
              class="work-organization-settings" navigate={if @organization.role == :owner || Ritmica.Permissions.available?(@organization, :network_catalog), do: NetworkWorkspace.landing(@organization, @branch && @branch.id), else: PublicationLive.path(@organization.id, @branch && @branch.id)}
              data-visit-exit>
              <.icon name="settings" /><span>{gettext("Настройки организации")}</span>
            </.link>
          </div>
          <div class="work-branch-group">
            <div :if={Map.get(@organization,:mode) != :master} class="work-branch-heading">
              <h2>{gettext("Филиалы")}</h2>
              <.link :if={@organization.role == :owner} id="sidebar-add-branch"
                data-visit-exit aria-haspopup="dialog" aria-label={gettext("Добавить филиал")}
                navigate={StudioLive.network_path(@organization.id, @branch && @branch.id, %{"add_branch" => "1", "branch_trigger" => "sidebar"})}>
                <span aria-hidden="true">+</span>{gettext("Добавить")}
              </.link>
            </div>
            <nav aria-label={if Map.get(@organization,:mode) == :master, do: gettext("Рабочий кабинет"), else: gettext("Филиалы")}>
              <.link :for={item <- @choices.branches} :if={target = WorkplaceScope.branch_entry_path(@organization, item.id, @journal_context)} navigate={target}
                data-visit-exit
                data-workspace-option={item.id} class="work-nav-item"
                aria-current={if !@network && @branch && @branch.id == item.id, do: "true"}>
                <span>{if Map.get(@organization,:mode) == :master, do: gettext("Рабочий кабинет"), else: item.name}</span>
                <span :if={!@network && @branch && @branch.id == item.id} aria-hidden="true">✓</span>
              </.link>
            </nav>
          </div>
        </div>
        <div :if={@choices.others != []} class="work-branch-group" data-workspace-panel="organizations" hidden>
          <div class="work-branch-heading">
            <h2>{gettext("Организации")}</h2>
            <button type="button" data-workspace-show="branches">
              <.icon name="arrow-left" />{gettext("Назад")}
            </button>
          </div>
          <nav aria-label={gettext("Организации")}>
            <button type="button" class="work-nav-item" data-workspace-show="branches"
              data-workspace-organization={@organization.id} aria-current="true">
              <span>{@organization.name}</span><span aria-hidden="true">✓</span>
            </button>
            <.link :for={{org, branches} <- @choices.others}
              navigate={organization_target(org, branches)} data-visit-exit class="work-nav-item"
              data-network-path={if org.role == :owner, do: NetworkWorkspace.landing(org, nil)}
              data-workspace-network={if org.role == :owner && length(branches) > 1, do: org.id}
              data-workspace-organization={org.id}
              data-branch-ids={Enum.map_join(branches, " ", & &1.id)}>
              <span>{org.name}</span>
            </.link>
          </nav>
        </div>
        <form :if={@operator_visit} action="/operator/return" method="post" class="work-operator-return">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <SaladUI.Button.button type="submit" class="work-button work-primary">{gettext("Панель администратора Ritmica")}</SaladUI.Button.button>
        </form>
      </div>
      <div class="work-sidebar-scroll">
      <p :if={@branch && !@network && @section == :branch_report && Ritmica.Permissions.available?(@organization, :journal)} class="work-hint">{gettext("Открыть расписание на дату")}</p>
      <ritmica-calendar :if={@branch && !@network && Ritmica.Permissions.available?(@organization, :journal)} data-journal={@calendar_path || journal(@organization, @branch)} data-day={@calendar_date} data-week-start={@week_start}></ritmica-calendar>
      <RitmicaWeb.BranchPanelUI.navigation :if={@panel && @panel.prefs.enabled} panel={@panel}>
        <:top :if={@schedule_group}>
          <.schedule_group group={@schedule_group} current={@current} />
        </:top>
      </RitmicaWeb.BranchPanelUI.navigation>
      <nav :if={!@panel || !@panel.prefs.enabled} class="work-sidebar-nav" id="work-sidebar-nav" aria-label={gettext("Рабочие разделы")}>
        <%= for {icon, title, links} = group <- @groups do %>
          <%= if group == @schedule_group do %>
            <.schedule_group group={group} current={@current} />
          <% else %>
            <div class={["work-nav-group", active?(links, @current) && "is-active"]}>
              <%= case links do %>
                <% [{key, _name, target}] when key not in [:audit, :notifications, :publication, :bonuses, :loyalty, :branch_promotions, :passes, :certificates] -> %>
                  <.link navigate={unless @registry_paths[key], do: target} patch={@registry_paths[key]} class="work-nav-item" data-tooltip={title} aria-label={title} aria-current={if key == @current, do: "page"}>
                    <.icon name={icon} /><span class="work-nav-label">{title}</span>
                  </.link>
                <% _ -> %>
                  <RitmicaWeb.Disclosure.section open={active?(links, @current)} class="work-nav-disclosure"
                    trigger_class="work-nav-item" role="group" aria-label={title}>
                    <:title><.icon name={icon} /><span class="work-nav-label">{title}</span></:title>
                    <div class="work-nav-children">
                      <.link :for={{key, name, target} <- links}
                        navigate={unless @registry_paths[key], do: target} patch={@registry_paths[key]} class="work-nav-item"
                        aria-current={if key == @current, do: "page"}>{name}</.link>
                    </div>
                  </RitmicaWeb.Disclosure.section>
              <% end %>
            </div>
          <% end %>
        <% end %>
      </nav>
      </div>
      <RitmicaWeb.WorkplaceControls.toast :if={assigns[:panel_error]} kind="error">{assigns[:panel_error]}</RitmicaWeb.WorkplaceControls.toast>
      <RitmicaWeb.BranchPanelLive.star :if={@panel && @panel.current} current={@panel.current} favorites={@panel.prefs.favorites} />
      <.account_footer quick_panel={@panel && @panel.prefs.enabled} actor={@actor} org_id={@organization && @organization.id}
        role={if @organization, do: WorkplaceLayout.role_label(Ritmica.Permissions.profile(@organization), Map.get(@organization, :role_policies, %{})), else: if(@operator, do: WorkplaceLayout.role_label(:operator))}
        home={@home} />
    </aside>
    """
  end

  defp pro_schedule_group(%{
         organization: org,
         branch: branch,
         network: false,
         operator: false,
         groups: groups
       })
       when not is_nil(branch) do
    if GroupsLive.pro_schedule?(org),
      do: Enum.find(groups, fn {icon, _, _} -> icon == "calendar-days" end)
  end

  defp pro_schedule_group(_), do: nil

  attr(:group, :any, required: true)
  attr(:current, :any, required: true)

  defp schedule_group(assigns) do
    {icon, title, links} = assigns.group
    primary = List.keyfind(links, :journal, 0)
    assigns = assign(assigns, icon: icon, title: title, links: links, primary: primary)

    ~H"""
    <div id="work-nav-schedule" class={["work-nav-group", "work-nav-schedule", @primary && "has-primary", active?(@links, @current) && "is-active"]}>
      <.link :if={@primary} navigate={elem(@primary, 2)} class="work-nav-item work-nav-schedule-link" data-tooltip={@title} aria-label={@title}
        aria-current={if @current == :journal && length(@links) == 1, do: "page"}>
        <.icon name={@icon} /><span class="work-nav-label">{@title}</span>
      </.link>
      <RitmicaWeb.Disclosure.section :if={!@primary || length(@links) > 1} open={active?(@links, @current)}
        class="work-nav-disclosure" trigger_class="work-nav-item work-nav-schedule-toggle" role="group" aria-label={@title}>
        <:title>
          <span :if={@primary} class="work-sr-only">{gettext("Разделы расписания")}</span>
          <.icon :if={!@primary} name={@icon} />
          <span :if={!@primary} class="work-nav-label">{@title}</span>
        </:title>
        <div class="work-nav-children">
          <.link :for={{key, label, target} <- @links} navigate={target} class="work-nav-item" data-schedule-section={key}
            aria-current={if key == @current, do: "page"}>{label}</.link>
        </div>
      </RitmicaWeb.Disclosure.section>
    </div>
    """
  end

  def branch_destinations(org, branch) do
    groups = nav_groups(%{organization: org, branch: branch, section: nil, report_params: %{}})
    panel_destinations(org, branch, groups)
  end

  defp panel_destinations(org, branch, groups) do
    navigation =
      for {_, _, links} <- groups,
          {key, label, path} <- links,
          key != :stores and
            not String.starts_with?(path, "/admin/organizations/#{org.id}/network"),
          do: {catalog_panel_key(key), label, path}

    settings =
      for {key, label} <- StudioLive.sections(org),
          key != "schedule",
          do: {key, label, StudioLive.path(org.id, key, branch.id)}

    loyalty =
      if RitmicaWeb.LoyaltyLive.available?(org),
        do: [
          {"loyalty_index", gettext("Лояльность"), RitmicaWeb.LoyaltyLive.path(org.id, branch.id)}
        ],
        else: []

    benefits =
      for {key, label} <- FinanceLive.benefit_sections(org),
          do: {to_string(key), label, FinanceLive.path(org.id, key, branch.id)}

    exchange =
      for {kind, key, label, section, params} <- [
            {:visits, "visit_exchange", gettext("Обмен визитов с Excel"), :visit_exchange, %{}},
            {:customers, "customer_exchange", gettext("Обмен клиентами с Excel"), :clients,
             %{"exchange" => "1"}}
          ],
          Ritmica.Permissions.available?(org, :exchange),
          Ritmica.DataExchange.Policy.authorize_kind(org, kind) == :ok,
          kind != :customers or Ritmica.Permissions.available?(org, :customers),
          do: {key, label, OperationsLive.path(org.id, section, branch.id, params)}

    audit =
      for {:audit, label} <- OperationsLive.sections(org),
          do: {"audit", label, OperationsLive.path(org.id, :audit, branch.id)}

    Enum.uniq_by(navigation ++ settings ++ loyalty ++ benefits ++ exchange ++ audit, &elem(&1, 0))
  end

  # Sidebar catalog links share their navigation group with the separate issued-item registers.
  defp catalog_panel_key(:passes), do: "pass_types"
  defp catalog_panel_key(:certificates), do: "certificate_types"
  defp catalog_panel_key(key), do: to_string(key)

  def panel_defaults(destinations) do
    keys = Enum.map(destinations, &elem(&1, 0))
    basic = Enum.filter(~w(journal clients services work_schedule day_overview), &(&1 in keys))
    Enum.take(basic ++ (keys -- basic), 5)
  end

  defp panel_data(%{branch: branch, organization: org, network: false, operator: false} = assigns)
       when not is_nil(branch) and not is_nil(org) do
    destinations = assigns.destinations
    prefs = assigns.panel_preferences
    section = assigns[:panel_section] || assigns.section
    key = if section == "promotions", do: "branch_promotions", else: to_string(section)
    current = if List.keymember?(destinations, key, 0), do: key
    panel = %{prefs: prefs, current: current}

    if prefs.enabled do
      RitmicaWeb.BranchPanelUI.build(panel, destinations, assigns.actor, org, branch)
    else
      panel
    end
  end

  defp panel_data(_assigns), do: nil

  defp workspace_choices(%{organization: nil}), do: %{branches: [], others: []}

  defp workspace_choices(%{actor: actor, organization: current}) do
    {:ok, organizations} = Organizations.list_for_account(actor)
    branches = actor |> Organizations.workplace_branches() |> Enum.group_by(& &1.organization_id)

    others =
      for org <- organizations,
          org.id != current.id,
          available = Map.get(branches, org.id, []),
          org.role == :owner or available != [],
          do: {org, available}

    %{branches: Map.get(branches, current.id, []), others: others}
  end

  defp organization_target(org, [branch]),
    do: WorkplaceScope.branch_entry_path(org, branch.id) || "/admin/organizations/#{org.id}"

  defp organization_target(%{role: :owner} = org, _branches),
    do: NetworkWorkspace.landing(org, nil)

  defp organization_target(org, [branch | _]), do: organization_target(org, [branch])

  defp account_footer(assigns) do
    assigns =
      assign(assigns, :profile, Ritmica.Identity.workplace_profile(assigns.actor, assigns.org_id))

    ~H"""
    <div class="work-sidebar-footer">
      <SaladUI.Button.button type="button" variant="outline" class="work-account-trigger" aria-label={gettext("Аккаунт: ") <> @profile.name}
        aria-controls="work-account-menu" {%{popovertarget: "work-account-menu"}}>
        <.account_avatar profile={@profile} />
        <span class="work-nav-label">{@profile.name}</span>
        <.icon name="chevrons-up-down" />
      </SaladUI.Button.button>
      <div id="work-account-menu" class="work-account-menu" popover="auto" aria-label={gettext("Меню аккаунта")}>
        <div class="work-account-heading">
          <.account_avatar profile={@profile} />
          <div><strong>{@profile.name}</strong><small :if={@role}>{@role}</small></div>
        </div>
        <RitmicaWeb.BranchPanelUI.toggle :if={!is_nil(@quick_panel)} enabled={@quick_panel} />
        <div class="work-preference-row">
          <div class="work-segments" role="group" aria-label={gettext("Тема")}>
            <SaladUI.Button.button :for={{mode, icon, label} <- [{"system", "monitor", gettext("Системная тема")}, {"dark", "moon", gettext("Тёмная тема")}, {"light", "sun", gettext("Светлая тема")}]}
              type="button" data-theme-mode={mode} aria-label={label} data-tooltip={label}
              aria-pressed={to_string(mode == "system")} phx-mounted={Phoenix.LiveView.JS.ignore_attributes("aria-pressed")}>
              <.icon name={icon} />
            </SaladUI.Button.button>
          </div>
        </div>
        <form class="work-preference-row" action={@home <> "/language"} method="post" data-language-form>
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <input type="hidden" name="return_to" value={@home} />
          <div class="work-segments" role="group" aria-label={gettext("Язык интерфейса")}>
            <SaladUI.Button.button :for={{code, label} <- [{"ru", "Русский"}, {"en", "English"}]}
              type="submit" name="locale" value={code} lang={code} aria-pressed={to_string(Ritmica.Gettext.locale() == code)}>{label}</SaladUI.Button.button>
          </div>
        </form>
        <form method="post" action={@home <> "/sign-out"} data-work-signout>
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <SaladUI.Button.button type="submit"><.icon name="log-out" />{gettext("Выйти")}</SaladUI.Button.button>
        </form>
      </div>
    </div>
    """
  end

  defp account_avatar(assigns) do
    ~H"""
    <RitmicaWeb.StaffAvatar.avatar name={@profile.name} photo={@profile.photo} />
    """
  end

  def rail_toggle(assigns) do
    ~H"""
    <ritmica-rail-toggle>
      <SaladUI.Button.button type="button" variant="outline" class="work-menu-toggle"
        data-journal-rail aria-controls="work-sidebar-nav" aria-expanded="true"
        aria-label={gettext("Свернуть или развернуть меню")} data-tooltip={gettext("Боковое меню")}>
        <.icon name="panel-left" />
      </SaladUI.Button.button>
    </ritmica-rail-toggle>
    """
  end

  attr(:name, :string, required: true)

  defp icon(assigns) do
    ~H"""
    <svg class="work-nav-icon" width="18" height="18" fill="none" stroke="currentColor"
      stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <use href={"/work-assets/vendor/lucide.svg#" <> @name} />
    </svg>
    """
  end

  defp current_section(%{section: section}) when section in ["services", "categories"],
    do: section

  defp current_section(%{section: "promotions"}), do: :branch_promotions
  defp current_section(%{section: section}) when is_binary(section), do: :settings_index

  defp current_section(%{section: key})
       when key in [:network_profile, :network_payments, :payroll_rules],
       do: :network_settings

  defp current_section(%{section: :audit}), do: :settings_index
  defp current_section(%{section: :visit_exchange}), do: :journal
  defp current_section(%{section: :groups, organization: %{role: :performer}}), do: :journal
  defp current_section(%{section: section}), do: section

  defp active?(links, section), do: Enum.any?(links, fn {key, _, _} -> key == section end)

  defp nav_groups(%{network: true, organization: org, branch: branch} = assigns)
       when not is_nil(org) do
    bid = branch && branch.id
    overview = gettext("Сводка")
    branches = gettext("Филиалы")
    settings = gettext("Настройки организации")
    services = gettext("Услуги")
    team = gettext("Команда")
    loyalty = gettext("Лояльность")
    records = gettext("Записи")
    customers = gettext("Клиенты")

    params =
      ReportWorkspace.navigation_params(assigns.section, :network_report, assigns.report_params)

    [
      {"layout-dashboard", overview,
       if(NetworkWorkspace.reports?(org),
         do: [{:network_report, overview, NetworkWorkspace.path(org.id, :overview, bid, params)}],
         else: []
       )},
      {"chart-no-axes-column-increasing", gettext("Аналитика"),
       if(NetworkWorkspace.reports?(org),
         do:
           report_links(
             [network_analytics: gettext("Организация"), staff_analytics: gettext("Сотрудники")],
             org.id,
             bid,
             assigns
           ),
         else: []
       )},
      {"globe", gettext("Каналы продаж"), sales_channels(org, bid)},
      {"megaphone", gettext("Реклама"),
       growth_links(GrowthLive.advertising_sections(org), org.id, bid)},
      {"map-pin", branches,
       if(Map.get(org, :mode) == :master,
         do: [],
         else: [{:network_branches, branches, NetworkWorkspace.path(org.id, :branches, bid)}]
       )},
      {"clipboard-list", services,
       [
         {:network_services, gettext("Настройки услуг"),
          NetworkWorkspace.path(org.id, :services, bid)},
         {:network_service_categories, gettext("Категории"),
          NetworkWorkspace.path(org.id, "services/categories", bid)}
       ]},
      {"users-round", team,
       [
         {:network_team, gettext("Сотрудники"), NetworkWorkspace.path(org.id, :team, bid)},
         {:network_roles, gettext("Роли"), NetworkWorkspace.path(org.id, "team/roles", bid)}
       ]
       |> Enum.reject(fn {key, _, _} ->
         key == :network_roles and
           not StudioLive.allowed_section?(org, "team/roles", :network_roles)
       end)},
      {"calendar-days", records,
       [{:network_records, records, NetworkWorkspace.path(org.id, :records, bid)}]},
      {"book-user", customers,
       [{:network_customers, customers, NetworkWorkspace.path(org.id, :customers, bid)}]},
      {"gift", loyalty,
       if(NetworkWorkspace.loyalty?(org),
         do: [
           {:network_certificates, gettext("Сертификаты"),
            FinanceLive.catalog_path(org.id, "certificate", bid)},
           {:network_passes, gettext("Абонементы"), FinanceLive.catalog_path(org.id, "pass", bid)}
         ],
         else: []
       ) ++
         if(:crm in org.enabled_blocks,
           do: [
             {:network_promotions, gettext("Акции"),
              NetworkWorkspace.path(org.id, "loyalty/promotions", bid)}
           ],
           else: []
         )},
      {"settings", settings,
       [{:network_settings, settings, NetworkWorkspace.path(org.id, :settings, bid)}]}
    ]
    |> Enum.reject(fn {_, _, links} -> links == [] end)
    |> Enum.filter(fn {_, _, [{key, _, _} | _]} ->
      org.role == :owner or key == :publication or
        (key == :network_services and Ritmica.Permissions.available?(org, :network_catalog))
    end)
  end

  defp nav_groups(%{operator: true}) do
    [
      {"building-2", gettext("Организации"),
       [{:organizations, gettext("Организации"), "/operator"}]},
      {"book-user", gettext("Контрагенты"),
       [{:counterparties, gettext("Контрагенты"), "/operator/counterparties"}]},
      {"plug", gettext("Интеграции"),
       [{:integrations, gettext("Интеграции"), "/operator/integrations"}]}
    ]
  end

  defp nav_groups(%{organization: nil}) do
    [
      {"layout-dashboard", gettext("Рабочий кабинет"),
       [{:entry, gettext("Рабочий кабинет"), "/admin"}]}
    ]
  end

  defp nav_groups(%{organization: org, branch: branch} = assigns) do
    bid = branch && branch.id
    journal_title = gettext("Расписание")

    operations =
      Enum.map(OperationsLive.sections(org), fn {key, name} ->
        {key, name, OperationsLive.path(org.id, key, bid)}
      end)

    settings =
      if StudioLive.allowed_section?(org, :settings_index, :settings),
        do: [
          {:settings_index, gettext("Настройки"), StudioLive.path(org.id, :settings_index, bid)}
        ],
        else: []

    clients = Enum.filter(operations, fn {key, _, _} -> key == :clients end)
    notifications = Enum.filter(operations, fn {key, _, _} -> key == :notifications end)

    crm = Keyword.drop(GrowthLive.crm_sections(org), [:loyalty, :bonuses])

    clients =
      if crm == [] and notifications == [],
        do: clients,
        else:
          Enum.map(clients, fn {key, _, target} -> {key, gettext("Клиентская база"), target} end)

    {analytics, payroll} = ReportWorkspace.navigation_sections(org)
    own_only = Ritmica.Permissions.own_only?(org)

    pro_schedule = branch && GroupsLive.pro_schedule?(org)

    work_schedule =
      if branch && (org.role in [:owner, :admin] || own_only) do
        [
          {:work_schedule, gettext("График работы"),
           "/admin/organizations/#{org.id}/branches/#{bid}/work-schedule"}
        ]
      else
        []
      end

    schedule_links =
      if pro_schedule do
        groups =
          if GroupsLive.enabled?(org) && GroupsLive.manager?(org),
            do: [{:groups, gettext("Групповые занятия"), GroupsLive.path(org.id, bid)}],
            else: []

        [{:journal, gettext("Журнал записей"), journal(org, branch)}] ++
          groups ++
          [
            {:personal_schedule, gettext("Персональные занятия"),
             RitmicaWeb.JournalPaths.personal_path(org.id, bid)}
          ] ++
          work_schedule
      else
        [{:journal, journal_title, journal(org, branch)}]
      end

    [
      {"credit-card", gettext("Касса и платежи"),
       if(org.role != :owner && RitmicaWeb.StoresLive.available?(org),
         do: [{:stores, gettext("Касса и платежи"), RitmicaWeb.StoresLive.path(org.id)}],
         else: []
       )},
      {"calendar-days", journal_title, schedule_links},
      {"layout-dashboard", gettext("Обзор дня"),
       if(branch && DayOverviewLive.available?(org),
         do: [{:day_overview, gettext("Обзор дня"), DayOverviewLive.path(org.id, bid)}],
         else: []
       )},
      {"book-user", gettext("Клиенты"),
       clients ++ growth_links(crm, org.id, bid) ++ notifications},
      {"clipboard-list", gettext("Услуги"), ServiceNavigation.links(org, branch)},
      {"clock", gettext("График работы"), if(pro_schedule, do: [], else: work_schedule)},
      {"gift", gettext("Лояльность"), loyalty_links(org, bid)},
      {"wallet", gettext("Финансы"),
       finance_links(FinanceLive.finance_sections(org), org.id, bid)},
      {"chart-no-axes-column-increasing",
       if(own_only, do: gettext("Моя статистика"), else: gettext("Аналитика")),
       report_links(analytics, org.id, bid, assigns)},
      {"calculator", gettext("Расчёт зарплат"), report_links(payroll, org.id, bid, assigns)},
      {"settings", gettext("Настройки"), settings}
    ]
    |> Enum.map(fn {icon, title, links} ->
      visible =
        Enum.reject(links, fn {key, _, _} ->
          permission =
            %{
              journal: :journal,
              personal_schedule: :journal,
              staff: :catalog,
              work_schedule: :schedule
            }[key]

          permission && not Ritmica.Permissions.available?(org, permission)
        end)

      {icon, title, visible}
    end)
    |> Enum.reject(fn {_, _, links} -> links == [] end)
  end

  defp report_links(sections, org, branch, assigns) do
    Enum.map(sections, fn {key, title} ->
      params = ReportWorkspace.navigation_params(assigns.section, key, assigns.report_params)
      {key, title, ReportWorkspace.path(org, key, branch, params)}
    end)
  end

  defp loyalty_links(_, nil), do: []

  defp loyalty_links(org, bid) do
    promotions =
      if StudioLive.allowed_section?(org, "promotions", :settings) &&
           Ritmica.Permissions.available?(org, :crm),
         do: [{:branch_promotions, gettext("Акции"), StudioLive.path(org.id, "promotions", bid)}],
         else: []

    benefits =
      for {key, label, kind} <- [
            {:certificates, gettext("Сертификаты"), "certificate"},
            {:passes, gettext("Абонементы"), "pass"}
          ],
          Keyword.has_key?(FinanceLive.benefit_sections(org), key),
          do: {key, label, FinanceLive.path(org.id, :types, bid, %{"kind" => kind})}

    crm = Keyword.take(GrowthLive.crm_sections(org), [:loyalty, :bonuses])
    promotions ++ benefits ++ growth_links(crm, org.id, bid)
  end

  defp growth_links(sections, org, branch) do
    Enum.map(sections, fn {key, label} -> {key, label, GrowthLive.path(org, key, branch)} end)
  end

  defp sales_channels(org, branch) do
    booking =
      cond do
        PublicationLive.enabled?(org) ->
          [{:publication, gettext("Онлайн-запись"), PublicationLive.path(org.id, branch)}]

        org.role == :owner ->
          [{:publication, gettext("Онлайн-запись"), StudioLive.availability_path(org.id, nil)}]

        true ->
          []
      end

    if org.role == :owner do
      booking ++
        [
          {:channel_site, gettext("Сайт"),
           NetworkWorkspace.path(org.id, "channels/site", branch)},
          {:channel_app, gettext("Приложение"),
           NetworkWorkspace.path(org.id, "channels/app", branch)}
        ]
    else
      booking
    end
  end

  defp finance_links(sections, org, branch) do
    Enum.map(sections, fn {key, label} -> {key, label, FinanceLive.path(org, key, branch)} end)
  end

  defp journal(org, nil), do: "/admin/organizations/#{org.id}"
  defp journal(org, branch), do: "/admin/organizations/#{org.id}/branches/#{branch.id}/journal"

  defp calendar_date(%{branch: nil}), do: nil
  defp calendar_date(%{day: %Date{} = day}), do: day

  defp calendar_date(%{branch: branch}),
    do: branch.time_zone |> DateTime.now!() |> DateTime.to_date()
end

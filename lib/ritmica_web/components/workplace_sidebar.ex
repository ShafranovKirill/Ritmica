defmodule RitmicaWeb.WorkplaceSidebar do
  import RitmicaWeb.WorkplaceSidebar.ActiveSection
  import RitmicaWeb.WorkplaceSidebar.SidebarSections
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  alias Ritmica.Organizations

  alias RitmicaWeb.{
    FinanceLive,
    GroupsLive,
    NetworkWorkspace,
    OperationsLive,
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
  attr(:calendar_patch, :boolean, default: false)
  attr(:week_start, :any, default: nil)
  attr(:day, :any, default: nil)
  attr(:exchange, :boolean, default: false)
  attr(:network, :boolean, default: false)
  attr(:operator, :boolean, default: false)
  attr(:registry_paths, :map, default: %{})
  attr(:report_params, :map, default: %{})

  def sidebar(assigns) do
    assigns = assign(assigns, :network, is_nil(assigns.branch) && assigns.network)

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
      data-journal-day={if @section == :journal, do: @day}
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
          </div>
          <div class="work-branch-group">
            <div :if={Map.get(@organization,:mode) != :master} class="work-branch-heading">
              <h2>{gettext("Филиалы")}</h2>
              <.link :if={Ritmica.Permissions.available?(@organization, :manage_branches)} id="sidebar-add-branch"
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
              data-workspace-branch-paths={if length(branches) > 1, do: organization_branch_paths(org, branches)}
              data-workspace-default-path={if length(branches) > 1, do: organization_target(org, branches)}
              data-workspace-organization={org.id}>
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
      <ritmica-calendar :if={@branch && !@network && Ritmica.Permissions.available?(@organization, :journal)}
        id="sidebar-journal-calendar" phx-hook="SidebarJournalCalendar"
        data-navigation={if @calendar_patch, do: "patch", else: "navigate"}
        data-journal={@calendar_path || journal(@organization, @branch)} data-day={@calendar_date} data-week-start={@week_start}></ritmica-calendar>
      <RitmicaWeb.BranchPanelUI.navigation :if={@panel && @panel.prefs.enabled} panel={@panel}>
        <:top :if={@schedule_group}>
          <.nav_group group={@schedule_group} current={@current} schedule quick />
        </:top>
      </RitmicaWeb.BranchPanelUI.navigation>
      <nav :if={!@panel || !@panel.prefs.enabled} class="work-sidebar-nav" id="work-sidebar-nav" aria-label={gettext("Рабочие разделы")}>
        <.nav_group :for={group <- @groups} group={group} current={@current}
          registry_paths={@registry_paths} schedule={group == @schedule_group} />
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
  attr(:registry_paths, :map, default: %{})
  attr(:schedule, :boolean, default: false)
  attr(:quick, :boolean, default: false)

  defp nav_group(assigns) do
    {icon, title, links} = assigns.group

    assigns =
      assign(assigns,
        icon: icon,
        title: title,
        links: links,
        active: active?(links, assigns.current)
      )

    ~H"""
    <div id={if @schedule, do: "work-nav-schedule"} class={["work-nav-group", @active && "is-active"]}>
      <%= case @links do %>
        <% [{key, _name, target}] when key not in [:audit, :notifications, :publication, :bonuses, :loyalty, :branch_promotions, :passes, :certificates, :day_overview, :network_records, :network_report, :network_customers, :network_team, :network_roles] -> %>
          <.link navigate={unless @registry_paths[key], do: target} patch={@registry_paths[key]} class="work-nav-item" data-tooltip={@title} aria-label={@title}
            data-schedule-section={if @schedule, do: key} aria-current={if key == @current, do: "page"}>
            <.icon name={@icon} /><span class="work-nav-label">{@title}</span>
          </.link>
        <% _ -> %>
          <RitmicaWeb.Disclosure.section open={@active}
            class={["work-nav-disclosure", @quick && "branch-panel-section"]}
            trigger_class={if @quick, do: "work-nav-item branch-panel-heading", else: "work-nav-item"}
            role="group" aria-label={@title}>
            <:title>
              <span :if={@quick} class="branch-panel-group-icon" aria-hidden="true"><.icon name={@icon} /></span>
              <.icon :if={!@quick} name={@icon} />
              <span class="work-nav-label">{@title}</span>
            </:title>
            <div class="work-nav-children">
              <.link :for={{key, name, target} <- @links}
                navigate={unless @registry_paths[key], do: target} patch={@registry_paths[key]} class="work-nav-item"
                data-schedule-section={if @schedule, do: key} aria-current={if key == @current, do: "page"}>{name}</.link>
            </div>
          </RitmicaWeb.Disclosure.section>
      <% end %>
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
          do: {catalog_panel_key(key), label, path}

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

    {_, payroll} = ReportWorkspace.navigation_sections(org)

    legacy =
      for {key, label} <- payroll,
          do: {to_string(key), label, ReportWorkspace.path(org.id, key, branch.id)}

    internal =
      for {_, _, links} <- RitmicaWeb.BranchSettingsNavigation.groups(org, branch.id),
          {key, label, url} <- links,
          do: {to_string(key), label, url}

    reports =
      if NetworkWorkspace.reports?(org),
        do: [
          {"network_analytics", gettext("Аналитика организации"),
           NetworkWorkspace.path(org.id, :network_analytics, branch.id)},
          {"staff_analytics", gettext("Аналитика сотрудников"),
           NetworkWorkspace.path(org.id, :staff_analytics, branch.id)}
        ],
        else: []

    Enum.uniq_by(
      navigation ++
        internal ++
        reports ++
        legacy ++
        loyalty ++
        benefits ++
        exchange ++
        Enum.map(shared_catalog(org, branch.id) ++ legacy_loyalty_links(org, branch.id), fn {key,
                                                                                             label,
                                                                                             path} ->
          {to_string(key), label, path}
        end),
      &elem(&1, 0)
    )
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

    key =
      case section do
        "promotions" -> "branch_promotions"
        :network_settings -> "settings_index"
        _ -> to_string(section)
      end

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

  defp organization_target(org, [branch | _]),
    do: WorkplaceScope.branch_entry_path(org, branch.id) || "/admin/organizations/#{org.id}"

  defp organization_target(%{role: :owner} = org, []),
    do: NetworkWorkspace.landing(org, nil)

  defp organization_branch_paths(org, branches) do
    paths =
      for branch <- branches,
          path = WorkplaceScope.branch_entry_path(org, branch.id),
          into: %{},
          do: {branch.id, path}

    Jason.encode!(paths)
  end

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

  defp calendar_date(%{branch: nil}), do: nil
  defp calendar_date(%{day: %Date{} = day}), do: day

  defp calendar_date(%{branch: branch}),
    do: branch.time_zone |> DateTime.now!() |> DateTime.to_date()
end

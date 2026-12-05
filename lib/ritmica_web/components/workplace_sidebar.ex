defmodule RitmicaWeb.WorkplaceSidebar do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  alias RitmicaWeb.{
    DayOverviewLive,
    FinanceLive,
    GroupsLive,
    GrowthLive,
    LoyaltyLive,
    OperationsLive,
    PublicationLive,
    ReportWorkspace,
    StudioLive,
    WorkplaceLayout
  }

  attr(:actor, :integer, required: true)
  attr(:work_token, :any, default: nil)
  attr(:performers, :any, default: nil)
  attr(:selected_staff, :list, default: [])
  attr(:organization, :any, default: nil)
  attr(:branch, :any, default: nil)
  attr(:branches, :list, default: [])
  attr(:section, :any, required: true)
  attr(:calendar_path, :string, default: nil)
  attr(:week_start, :any, default: nil)
  attr(:day, :any, default: nil)
  attr(:exchange, :boolean, default: false)
  attr(:network, :boolean, default: false)
  attr(:operator, :boolean, default: false)
  attr(:registry_paths, :map, default: %{})
  attr(:report_params, :map, default: %{})

  def sidebar(assigns) do
    assigns =
      assigns
      |> assign(:home, if(assigns.operator, do: "/operator", else: "/admin"))
      |> assign(
        :workspace_name,
        if(assigns.network && assigns.organization,
          do: gettext("Сеть · %{name}", name: assigns.organization.name),
          else: (assigns.branch && assigns.branch.name) || gettext("Выбор филиала")
        )
      )
      |> assign(:groups, nav_groups(assigns))
      |> assign(:current, current_section(assigns))
      |> assign(:calendar_date, calendar_date(assigns))

    ~H"""
    <aside class="work-sidebar" aria-label={gettext("Боковая панель")}>
      <div class="work-sidebar-brand">
        <SaladUI.Button.button :if={@organization} type="button" class="work-branch-trigger"
          {%{popovertarget: "work-branch-menu"}} aria-label={gettext("Выбор рабочего пространства · %{name}", name: @workspace_name)}>
          <img src="/work-assets/brand/ritmica-graphite.svg" alt="" width="32" height="32" />
          <span class="work-nav-label">{@workspace_name}</span>
          <.icon name="chevrons-up-down" />
        </SaladUI.Button.button>
        <.link :if={!@organization} navigate={@home} class="work-brand" aria-label="Ritmica">
          <img src="/work-assets/brand/ritmica-graphite.svg" alt="" width="32" height="32" />
        </.link>
        <SaladUI.Button.button type="button" class="work-sidebar-toggle" data-sidebar-toggle aria-controls="work-sidebar-nav"
          aria-label={gettext("Развернуть или свернуть меню")} aria-expanded="false" data-tooltip={gettext("Развернуть или свернуть меню")}>
          <.icon name="panel-left" />
        </SaladUI.Button.button>
      </div>
      <div :if={@organization} id="work-branch-menu" class="work-branch-menu" popover="auto"
        aria-label={gettext("Организация и филиалы")}>
        <div class="work-branch-org">
          <.link navigate="/admin" data-tooltip={gettext("Сменить организацию")}>{@organization.name}</.link>

        </div>
        <div class="work-branch-heading">
          <strong>{gettext("Филиалы")}</strong>
          <.link :if={@organization.role == :owner}
            navigate={StudioLive.network_path(@organization.id, @branch && @branch.id, %{"add_branch" => "1"}) <> "#detail-branch-new"}>
            {gettext("Добавить")}
          </.link>
        </div>
        <nav aria-label={gettext("Филиалы")}>
          <.link :for={item <- @branches} navigate={branch_target(assigns, item)} class="work-nav-item"
            aria-current={if !@network && @branch && @branch.id == item.id, do: "true"}>
            {item.name}<span :if={!@network && @branch && @branch.id == item.id} aria-hidden="true">✓</span>
          </.link>
        </nav>
        <div :if={@organization.role == :owner} class="work-branch-heading"><strong>{gettext("Сеть")}</strong></div>
        <.link :if={@organization.role == :owner} navigate={StudioLive.network_path(@organization.id, @branch && @branch.id)}
          class="work-nav-item">{gettext("Управление сетью")}</.link>
      </div>
      <ritmica-calendar :if={@branch && !@network} data-journal={@calendar_path || journal(@organization, @branch)} data-day={@calendar_date} data-week-start={@week_start}></ritmica-calendar>
      <nav class="work-sidebar-nav" id="work-sidebar-nav" aria-label={gettext("Рабочие разделы")}>
        <%= for {icon, title, links} <- @groups do %>
          <%= if match?([{:staff, _, _}], links) do %>
            <.live_component
              module={RitmicaWeb.SidebarStaff} id={"sidebar-staff-#{@organization.id}-#{@branch.id}"}
              actor={@actor} work_token={@work_token} org={@organization.id} branch={@branch}
              active={@section == :team || @selected_staff != []} selected_staff={@selected_staff}
              day={@calendar_date} performers={@performers} journal={@calendar_path || journal(@organization, @branch)} />
          <% else %>
            <div class={["work-nav-group", active?(links, @current) && "is-active"]}>
              <%= case links do %>
                <% [{key, _name, target}] -> %>
                  <.link navigate={target} class="work-nav-item" data-tooltip={title} aria-label={title} aria-current={if key == @current, do: "page"}>
                    <.icon name={icon} /><span class="work-nav-label">{title}</span>
                  </.link>
                <% _ -> %>
                  <details open={active?(links, @current)}>
                    <summary class="work-nav-item" data-tooltip={title} aria-label={title}>
                      <.icon name={icon} /><span class="work-nav-label">{title}</span><.icon name="chevron-down" />
                    </summary>
                    <div class="work-nav-children">
                      <.link :for={{key, name, target} <- links}
                        navigate={unless @registry_paths[key], do: target} patch={@registry_paths[key]} class="work-nav-item"
                        aria-current={if key == @current, do: "page"}>{name}</.link>
                    </div>
                  </details>
              <% end %>
            </div>
          <% end %>
        <% end %>
      </nav>
      <.account_footer actor={@actor} org_id={@organization && @organization.id}
        role={if @organization, do: WorkplaceLayout.role_label(@organization.role), else: if(@operator, do: gettext("Оператор"))}
        home={@home} />
    </aside>
    """
  end

  defp account_footer(assigns) do
    assigns =
      assign(assigns, :profile, Ritmica.Identity.workplace_profile(assigns.actor, assigns.org_id))

    ~H"""
    <div class="work-sidebar-footer">
      <SaladUI.Button.button type="button" class="work-account-trigger" aria-label={gettext("Аккаунт · ") <> @profile.name}
        aria-controls="work-account-menu" {%{popovertarget: "work-account-menu"}}>
        <SaladUI.Avatar.avatar class="work-account-avatar" aria-hidden="true">
          <img :if={@profile.photo} src={@profile.photo} alt="" />
          <span :if={!@profile.photo}>{RitmicaWeb.AdminFields.initials(@profile.name)}</span>
        </SaladUI.Avatar.avatar>
        <span class="work-nav-label">{@profile.name}</span>
        <.icon name="chevrons-up-down" />
      </SaladUI.Button.button>
      <div id="work-account-menu" class="work-account-menu" popover="auto" aria-label={gettext("Меню аккаунта")}>
        <div class="work-account-heading"><strong>{@profile.name}</strong><small :if={@role}>{@role}</small></div>
        <SaladUI.Button.button type="button" aria-pressed="false" data-theme-toggle>
          <.icon name="moon" />{gettext("Тёмная тема")}<span class="work-theme-switch" aria-hidden="true"></span>
        </SaladUI.Button.button>
        <form class="work-language" action={@home <> "/language"} method="post" data-language-form>
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <input type="hidden" name="return_to" value={@home} />
          <fieldset>
            <legend>{gettext("Язык интерфейса")}</legend>
            <SaladUI.Button.button :for={{code, label} <- [{"ru", "Русский"}, {"en", "English"}]}
              type="submit" name="locale" value={code} lang={code} aria-pressed={to_string(Ritmica.Gettext.locale() == code)}>
              {label}
            </SaladUI.Button.button>
          </fieldset>
        </form>
        <form method="post" action={@home <> "/sign-out"} data-work-signout>
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <SaladUI.Button.button type="submit"><.icon name="log-out" />{gettext("Выйти")}</SaladUI.Button.button>
        </form>
      </div>
    </div>
    """
  end

  def rail_toggle(assigns) do
    ~H"""
    <ritmica-rail-toggle>
      <SaladUI.Button.button type="button" class="journal-control journal-icon-control"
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

  defp current_section(%{section: section}) when is_binary(section), do: :settings_index

  defp current_section(%{section: key}) when key in [:loyalty, :types, :passes, :certificates],
    do: :loyalty_index

  defp current_section(%{section: :visit_exchange}), do: :journal
  defp current_section(%{section: :groups, organization: %{role: :performer}}), do: :journal
  defp current_section(%{section: :journal, selected_staff: [_ | _]}), do: :staff
  defp current_section(%{section: section}), do: section

  defp active?(links, section), do: Enum.any?(links, fn {key, _, _} -> key == section end)

  defp nav_groups(%{network: true, organization: org, branch: branch}) when not is_nil(org) do
    bid = branch && branch.id
    settings = gettext("Настройки сети")

    main = [
      {"building-2", settings, [{:network, settings, StudioLive.network_path(org.id, bid)}]}
    ]

    catalogs =
      for {key, kind, title} <- [
            {:network_certificates, "certificate", gettext("Виды сертификатов")},
            {:network_passes, "pass", gettext("Виды абонементов")}
          ],
          :passes_and_gift_cards in org.enabled_blocks do
        {"layers", title, [{key, title, FinanceLive.catalog_path(org.id, kind, bid)}]}
      end

    main ++ catalogs
  end

  defp nav_groups(%{operator: true}) do
    [
      {"building-2", gettext("Организации"),
       [{:organizations, gettext("Организации"), "/operator"}]},
      {"clipboard-list", gettext("Черновики подключения"),
       [{:drafts, gettext("Черновики"), "/operator?tab=drafts"}]}
    ]
  end

  defp nav_groups(%{organization: nil}) do
    [{"building-2", gettext("Организации"), [{:organizations, gettext("Организации"), "/admin"}]}]
  end

  defp nav_groups(%{organization: org, branch: branch} = assigns) do
    bid = branch && branch.id
    journal_title = if org.role == :performer, do: gettext("Мой график"), else: gettext("Журнал")

    operations =
      Enum.map(OperationsLive.sections(org), fn {key, name} ->
        {key, name, OperationsLive.path(org.id, key, bid)}
      end)

    settings =
      if StudioLive.sections(org) == [],
        do: [],
        else: [
          {:settings_index, gettext("Настройки"), StudioLive.path(org.id, :settings_index, bid)}
        ]

    {clients, operations} = Enum.split_with(operations, fn {key, _, _} -> key == :clients end)

    crm = Keyword.delete(GrowthLive.crm_sections(org), :loyalty)

    clients =
      if crm == [],
        do: clients,
        else:
          Enum.map(clients, fn {key, _, target} -> {key, gettext("Клиентская база"), target} end)

    group_links =
      if branch && GroupsLive.enabled?(org) && GroupsLive.manager?(org),
        do: [{:groups, gettext("Курсы и серии"), GroupsLive.path(org.id, bid)}],
        else: []

    {analytics, payroll} = ReportWorkspace.navigation_sections(org)

    [
      {"calendar-days", journal_title, [{:journal, journal_title, journal(org, branch)}]},
      {"layout-dashboard", gettext("Обзор дня"),
       if(branch && DayOverviewLive.available?(org),
         do: [{:day_overview, gettext("Обзор дня"), DayOverviewLive.path(org.id, bid)}],
         else: []
       )},
      {"users-round", gettext("Клиенты"), clients ++ growth_links(crm, org.id, bid)},
      {"users-round", gettext("Сотрудники"),
       if(branch && org.role in [:owner, :admin],
         do: [{:staff, gettext("Сотрудники"), nil}],
         else: []
       )},
      {"calendar-range", gettext("График работы"),
       if(branch && org.role in [:owner, :admin],
         do: [
           {:work_schedule, gettext("График работы"),
            "/admin/organizations/#{org.id}/branches/#{bid}/work-schedule"}
         ],
         else: []
       )},
      {"calendar-range", gettext("Курсы и серии"), group_links},
      {"calendar-days", gettext("Онлайн-запись"),
       if(PublicationLive.enabled?(org),
         do: [{:publication, gettext("Онлайн-запись"), PublicationLive.path(org.id, bid)}],
         else: []
       )},
      {"clipboard-list", gettext("Лояльность"),
       if(LoyaltyLive.available?(org),
         do: [{:loyalty_index, gettext("Лояльность"), LoyaltyLive.path(org.id, bid)}],
         else: []
       )},
      {"list-checks", gettext("Финансы"),
       finance_links(FinanceLive.finance_sections(org), org.id, bid)},
      {"layout-dashboard", gettext("Аналитика"), report_links(analytics, org.id, bid, assigns)},
      {"clipboard-list", gettext("Расчёт зарплат"), report_links(payroll, org.id, bid, assigns)},
      {"list-checks", gettext("Реклама"),
       growth_links(GrowthLive.advertising_sections(org), org.id, bid)},
      {"list-checks", gettext("Операции"), operations},
      {"settings-2", gettext("Настройки"), settings}
    ]
    |> Enum.reject(fn {_, _, links} -> links == [] end)
  end

  defp report_links(sections, org, branch, assigns) do
    Enum.map(sections, fn {key, title} ->
      params = ReportWorkspace.navigation_params(assigns.section, key, assigns.report_params)
      {key, title, ReportWorkspace.path(org, key, branch, params)}
    end)
  end

  defp growth_links(sections, org, branch) do
    Enum.map(sections, fn {key, label} -> {key, label, GrowthLive.path(org, key, branch)} end)
  end

  defp finance_links(sections, org, branch) do
    Enum.map(sections, fn {key, label} -> {key, label, FinanceLive.path(org, key, branch)} end)
  end

  defp journal(org, nil), do: "/admin/organizations/#{org.id}"
  defp journal(org, branch), do: "/admin/organizations/#{org.id}/branches/#{branch.id}/journal"

  defp branch_target(%{network: true, organization: org}, branch), do: journal(org, branch)

  defp branch_target(%{section: section, organization: org} = assigns, branch) do
    cond do
      section == :loyalty_index ->
        LoyaltyLive.path(org.id, branch.id)

      section == :settings_index or is_binary(section) ->
        StudioLive.path(org.id, section, branch.id)

      Keyword.has_key?(
        FinanceLive.finance_sections(org) ++ FinanceLive.benefit_sections(org),
        section
      ) ->
        FinanceLive.path(org.id, section, branch.id)

      Keyword.has_key?(
        GrowthLive.crm_sections(org) ++ GrowthLive.advertising_sections(org),
        section
      ) ->
        GrowthLive.path(org.id, section, branch.id)

      Keyword.has_key?(ReportWorkspace.sections(org), section) ->
        params = ReportWorkspace.navigation_params(section, section, assigns.report_params)
        ReportWorkspace.path(org.id, section, branch.id, params)

      section == :publication ->
        PublicationLive.path(org.id, branch.id)

      section == :work_schedule ->
        "/admin/organizations/#{org.id}/branches/#{branch.id}/work-schedule"

      section == :groups && GroupsLive.manager?(org) ->
        GroupsLive.path(org.id, branch.id)

      section == :day_overview ->
        DayOverviewLive.path(org.id, branch.id)

      section in [:clients, :windows, :waitlist, :notifications, :audit, :visit_exchange] ->
        params = if assigns.exchange, do: %{"exchange" => "1"}, else: %{}
        OperationsLive.path(org.id, section, branch.id, params)

      true ->
        journal(org, branch)
    end
  end

  defp calendar_date(%{branch: nil}), do: nil
  defp calendar_date(%{day: %Date{} = day}), do: day

  defp calendar_date(%{branch: branch}),
    do: branch.time_zone |> DateTime.now!() |> DateTime.to_date()
end

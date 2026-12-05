defmodule RitmicaWeb.WorkplaceSidebar do
  @moduledoc false
  use Phoenix.Component

  alias RitmicaWeb.{
    DayOverviewLive,
    FinanceLive,
    GroupsLive,
    GrowthLive,
    OperationsLive,
    PublicationLive,
    ReportWorkspace,
    StudioLive,
    WorkplaceLayout
  }

  attr(:actor, :any, default: nil)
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
  attr(:operator, :boolean, default: false)
  attr(:registry_paths, :map, default: %{})
  attr(:report_params, :map, default: %{})

  def sidebar(assigns) do
    assigns =
      assigns
      |> assign(:home, if(assigns.operator, do: "/operator", else: "/admin"))
      |> assign(:groups, nav_groups(assigns))
      |> assign(:current, current_section(assigns))
      |> assign(:calendar_date, calendar_date(assigns))

    ~H"""
    <aside class="work-sidebar" aria-label="Боковая панель">
      <div class="work-sidebar-brand">
        <button :if={@organization} type="button" class="work-branch-trigger"
          popovertarget="work-branch-menu" aria-label={"Выбор филиала · " <> ((@branch && @branch.name) || @organization.name)}>
          <img src="/work-assets/brand/ritmica-graphite.svg" alt="" width="32" height="32" />
          <span class="work-nav-label">{(@branch && @branch.name) || "Выбор филиала"}</span>
          <.icon name="chevrons-up-down" />
        </button>
        <.link :if={!@organization} navigate={@home} class="work-brand" aria-label="Ritmica">
          <img src="/work-assets/brand/ritmica-graphite.svg" alt="" width="32" height="32" />
        </.link>
        <button type="button" class="work-sidebar-toggle" data-sidebar-toggle aria-controls="work-sidebar-nav"
          aria-label="Развернуть или свернуть меню" aria-expanded="false" data-tooltip="Развернуть или свернуть меню">
          <.icon name="panel-left" />
        </button>
      </div>
      <div :if={@organization} id="work-branch-menu" class="work-branch-menu" popover="auto"
        aria-label="Организация и филиалы">
        <div class="work-branch-org">
          <.link navigate="/admin" data-tooltip="Сменить организацию">{@organization.name}</.link>
          <form method="post" action={@home <> "/sign-out"} data-work-signout>
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <button type="submit">Выйти</button>
          </form>
        </div>
        <div class="work-branch-heading">
          <strong>Филиалы</strong>
          <.link :if={@organization.role == :owner}
            navigate={StudioLive.path(@organization.id, "branches", @branch && @branch.id, %{"add_branch" => "1"}) <> "#detail-branch-new"}>
            Добавить
          </.link>
        </div>
        <nav aria-label="Филиалы">
          <.link :for={item <- @branches} navigate={branch_target(assigns, item)} class="work-nav-item"
            aria-current={if @branch && @branch.id == item.id, do: "true"}>
            {item.name}<span :if={@branch && @branch.id == item.id} aria-hidden="true">✓</span>
          </.link>
        </nav>
      </div>
      <ritmica-calendar :if={@branch} data-journal={@calendar_path || journal(@organization, @branch)} data-day={@calendar_date} data-week-start={@week_start}></ritmica-calendar>
      <nav class="work-sidebar-nav" id="work-sidebar-nav" aria-label="Рабочие разделы">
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
                <% [{first, _, target} | _] when first in [:branch_report, :payroll_calculation] -> %>
                  <div class="work-nav-split">
                    <.link navigate={target} class={["work-nav-item", active?(links, @current) && "is-active"]}
                      data-tooltip={title} aria-label={title}>
                      <.icon name={icon} /><span class="work-nav-label">{title}</span>
                    </.link>
                    <details id={"work-nav-#{first}-#{if active?(links, @current), do: @current, else: "idle"}"} open={active?(links, @current)}>
                      <summary class="work-nav-item work-nav-disclosure" aria-label={"Подразделы: #{title}"}>
                        <.icon name="chevron-down" />
                      </summary>
                      <div class="work-nav-children">
                        <.link :for={{key, name, href} <- links} navigate={href} class="work-nav-item"
                          aria-current={if key == @current, do: "page"}>{name}</.link>
                      </div>
                    </details>
                  </div>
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
      <div class="work-sidebar-footer">
        <span :if={@organization} class="work-sidebar-role work-nav-label">{WorkplaceLayout.role_label(@organization.role)}</span>
        <button type="button" class="work-nav-item" aria-label="Тёмная тема" aria-pressed="false" data-tooltip="Тёмная тема" data-theme-toggle>
          <.icon name="moon" /><span class="work-nav-label">Тёмная тема</span>
        </button>
        <form :if={!@organization} method="post" action={@home <> "/sign-out"} data-work-signout>
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <button type="submit" class="work-nav-item" data-tooltip="Выйти" aria-label="Выйти"><.icon name="log-out" /><span class="work-nav-label">Выйти</span></button>
        </form>
      </div>
    </aside>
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

  defp current_section(%{section: :visit_exchange}), do: :journal
  defp current_section(%{section: :groups, organization: %{role: :performer}}), do: :journal
  defp current_section(%{section: :journal, selected_staff: [_ | _]}), do: :staff
  defp current_section(%{section: section}), do: section

  defp active?(links, section), do: Enum.any?(links, fn {key, _, _} -> key == section end)

  defp nav_groups(%{operator: true}) do
    [
      {"building-2", "Организации", [{:organizations, "Организации", "/operator"}]},
      {"clipboard-list", "Черновики подключения",
       [{:drafts, "Черновики", "/operator?tab=drafts"}]}
    ]
  end

  defp nav_groups(%{organization: nil}) do
    [{"building-2", "Организации", [{:organizations, "Организации", "/admin"}]}]
  end

  defp nav_groups(%{organization: org, branch: branch} = assigns) do
    bid = branch && branch.id
    journal_title = if org.role == :performer, do: "Мой график", else: "Журнал"

    operations =
      Enum.map(OperationsLive.sections(org), fn {key, name} ->
        {key, name, OperationsLive.path(org.id, key, bid)}
      end)

    settings =
      Enum.map(StudioLive.sections(org), fn {key, name} ->
        {key, name, StudioLive.path(org.id, key, bid)}
      end)

    {clients, operations} = Enum.split_with(operations, fn {key, _, _} -> key == :clients end)

    crm = GrowthLive.crm_sections(org)

    clients =
      if crm == [],
        do: clients,
        else: Enum.map(clients, fn {key, _, target} -> {key, "Клиентская база", target} end)

    group_links =
      if branch && GroupsLive.enabled?(org) && GroupsLive.manager?(org),
        do: [{:groups, "Курсы и серии", GroupsLive.path(org.id, bid)}],
        else: []

    {analytics, payroll} = ReportWorkspace.navigation_sections(org)

    [
      {"calendar-days", journal_title, [{:journal, journal_title, journal(org, branch)}]},
      {"layout-dashboard", "Обзор дня",
       if(branch && DayOverviewLive.available?(org),
         do: [{:day_overview, "Обзор дня", DayOverviewLive.path(org.id, bid)}],
         else: []
       )},
      {"users-round", "Клиенты", clients ++ growth_links(crm, org.id, bid)},
      {"users-round", "Сотрудники",
       if(branch && org.role in [:owner, :admin], do: [{:staff, "Сотрудники", nil}], else: [])},
      {"calendar-range", "График работы",
       if(branch && org.role in [:owner, :admin],
         do: [
           {:work_schedule, "График работы",
            "/admin/organizations/#{org.id}/branches/#{bid}/work-schedule"}
         ],
         else: []
       )},
      {"calendar-range", "Курсы и серии", group_links},
      {"calendar-days", "Онлайн-запись",
       if(PublicationLive.enabled?(org),
         do: [{:publication, "Онлайн-запись", PublicationLive.path(org.id, bid)}],
         else: []
       )},
      {"clipboard-list", "Абонементы и сертификаты",
       finance_links(FinanceLive.benefit_sections(org), org.id, bid)},
      {"list-checks", "Финансы", finance_links(FinanceLive.finance_sections(org), org.id, bid)},
      {"layout-dashboard", "Аналитика", report_links(analytics, org.id, bid, assigns)},
      {"clipboard-list", "Расчёт зарплат", report_links(payroll, org.id, bid, assigns)},
      {"list-checks", "Реклама", growth_links(GrowthLive.advertising_sections(org), org.id, bid)},
      {"list-checks", "Операции", operations},
      {"settings-2", if(length(settings) == 1, do: "Расписание", else: "Настройки"), settings}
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

  defp branch_target(%{section: section, organization: org} = assigns, branch) do
    cond do
      is_binary(section) ->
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

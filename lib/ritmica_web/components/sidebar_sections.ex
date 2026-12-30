defmodule RitmicaWeb.WorkplaceSidebar.SidebarSections do
  @moduledoc false
  alias RitmicaWeb.NavigationItems
  alias RitmicaWeb.DayOverviewNavigation
  alias RitmicaWeb.FinanceNavigation
  alias RitmicaWeb.ServiceNavigation
  alias RitmicaWeb.GroupNavigation
  alias RitmicaWeb.GrowthNavigation
  alias RitmicaWeb.NetworkWorkspace
  alias RitmicaWeb.OperationsNavigation
  alias RitmicaWeb.PublicationNavigation
  alias RitmicaWeb.ReportNavigation
  alias RitmicaWeb.StudioNavigation

  def nav_groups(%{operator: true}) do
    for {key, path} <- [
          organizations: "/admin",
          counterparties: "/admin/counterparties",
          integrations: "/admin/integrations"
        ] do
      NavigationItems.group(key, [{key, NavigationItems.label(key), path}])
    end
  end

  def nav_groups(%{organization: nil}) do
    [NavigationItems.group(:entry, [{:entry, NavigationItems.label(:entry), "/panel"}])]
  end

  def nav_groups(%{organization: org, branch: branch} = assigns) do
    bid = branch && branch.id
    journal_title = NavigationItems.label(:schedule_group)

    operations =
      Enum.map(OperationsNavigation.sections(org), fn {key, name} ->
        {key, name, OperationsNavigation.path(org.id, key, bid)}
      end)

    settings =
      if RitmicaWeb.BranchSettingsNavigation.groups(org, nil) != [],
        do: [
          {:settings_index, NavigationItems.label(:settings_index),
           StudioNavigation.path(org.id, :settings_index, bid)}
        ],
        else: []

    clients = Enum.filter(operations, fn {key, _, _} -> key == :clients end)
    notifications = Enum.filter(operations, fn {key, _, _} -> key == :notifications end)

    crm = Keyword.drop(GrowthNavigation.crm_sections(org), [:loyalty, :bonuses])

    clients =
      if crm == [] and notifications == [],
        do: clients,
        else:
          Enum.map(clients, fn {key, _, target} ->
            {key, NavigationItems.label(:client_list), target}
          end)

    {analytics, _payroll} = ReportNavigation.navigation_sections(org)
    own_only = Ritmica.Permissions.own_only?(org)

    analytics_links =
      report_links(
        Keyword.take(analytics, [:branch_report, :personal_stats]),
        org.id,
        bid,
        assigns
      )

    analytics_links =
      if branch && DayOverviewNavigation.available?(org),
        do: [
          {:day_overview, NavigationItems.label(:day_overview),
           DayOverviewNavigation.path(org.id, bid)}
          | analytics_links
        ],
        else: analytics_links

    pro_schedule = branch && GroupNavigation.pro_schedule?(org)

    work_schedule =
      if branch && (org.role in [:owner, :admin] || own_only) do
        [
          {:work_schedule, NavigationItems.label(:work_schedule),
           "/panel/companies/#{org.id}/locations/#{bid}/work-schedule"}
        ]
      else
        []
      end

    schedule_links =
      if pro_schedule do
        groups =
          if GroupNavigation.enabled?(org) && GroupNavigation.manager?(org),
            do: [{:groups, NavigationItems.label(:groups), GroupNavigation.path(org.id, bid)}],
            else: []

        [{:journal, NavigationItems.label(:journal), journal(org, branch)}] ++
          groups ++
          [
            {:personal_schedule, NavigationItems.label(:personal_schedule),
             RitmicaWeb.GroupNavigation.path(org.id, bid, %{}, :personal)}
          ] ++
          work_schedule
      else
        [{:journal, journal_title, journal(org, branch)}]
      end

    [
      NavigationItems.group(:schedule_group, schedule_links),
      NavigationItems.group(:clients, clients ++ growth_links(crm, org.id, bid) ++ notifications),
      NavigationItems.group(:services, catalog_links(org, branch, bid)),
      NavigationItems.group(:work_schedule, if(pro_schedule, do: [], else: work_schedule)),
      NavigationItems.group(:benefits, loyalty_links(org, bid)),
      NavigationItems.group(
        :finance,
        finance_links(FinanceNavigation.finance_sections(org), org.id, bid)
      ),
      NavigationItems.group(if(own_only, do: :personal_stats, else: :analytics), analytics_links),
      NavigationItems.group(
        :promotion,
        sales_channels(org, bid) ++
          growth_links(
            Keyword.take(GrowthNavigation.advertising_sections(org), [:sources, :conversions]),
            org.id,
            bid
          )
      ),
      NavigationItems.group(:company, summaries(org, bid)),
      NavigationItems.group(:settings_index, settings)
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

          (is_nil(branch) and
             key not in [
               :network_services,
               :network_service_categories,
               :network_promotions,
               :network_passes,
               :network_certificates,
               :network_report,
               :network_customers,
               :network_records,
               :settings_index,
               :publication,
               :channel_site,
               :channel_app,
               :sources,
               :conversions
             ]) ||
            (permission && not Ritmica.Permissions.available?(org, permission))
        end)

      {icon, title, visible}
    end)
    |> Enum.reject(fn {_, _, links} -> links == [] end)
  end

  defp report_links(sections, org, branch, assigns) do
    Enum.map(sections, fn {key, title} ->
      params = ReportNavigation.navigation_params(assigns.section, key, assigns.report_params)
      {key, title, ReportNavigation.path(org, key, branch, params)}
    end)
  end

  defp loyalty_links(_, nil), do: []

  defp loyalty_links(org, bid) do
    promotions =
      if StudioNavigation.allowed_section?(org, "promotions", :settings) &&
           Ritmica.Permissions.available?(org, :crm),
         do: [
           {:branch_promotions, NavigationItems.label(:branch_promotions),
            StudioNavigation.path(org.id, "promotions", bid)}
         ],
         else: []

    benefits =
      for {key, label} <- [
            {:certificates, NavigationItems.label(:certificates)},
            {:passes, NavigationItems.label(:passes)}
          ],
          Keyword.has_key?(FinanceNavigation.benefit_sections(org), key),
          do: {key, label, FinanceNavigation.path(org.id, key, bid)}

    crm = Keyword.take(GrowthNavigation.crm_sections(org), [:loyalty, :bonuses])
    promotions ++ benefits ++ growth_links(crm, org.id, bid)
  end

  defp growth_links(sections, org, branch) do
    Enum.map(sections, fn {key, label} ->
      {key, label, GrowthNavigation.path(org, key, branch)}
    end)
  end

  defp summaries(org, bid) do
    for {key, section, label, allowed} <- [
          {:network_report, :overview, NavigationItems.label(:network_report),
           NetworkWorkspace.reports?(org)},
          {:network_customers, :customers, NavigationItems.label(:network_customers),
           Ritmica.Permissions.available?(org, :network_customers)},
          {:network_records, :records, NavigationItems.label(:network_records),
           Ritmica.Permissions.available?(org, :network_records)}
        ],
        allowed,
        do: {key, label, NetworkWorkspace.path(org.id, section, bid)}
  end

  defp catalog_links(org, branch, bid) do
    local =
      if branch && Ritmica.Permissions.available?(org, :edit_branch),
        do: ServiceNavigation.links(org, branch),
        else: []

    if Enum.any?(local, &(elem(&1, 0) in ["services", "categories"])),
      do: local,
      else: local ++ shared_catalog(org, bid)
  end

  def shared_catalog(org, bid) do
    if Ritmica.Permissions.available?(org, :network_catalog),
      do: [
        {:network_services, NavigationItems.label(:network_services),
         NetworkWorkspace.path(org.id, :services, bid)},
        {:network_service_categories, NavigationItems.label(:network_service_categories),
         NetworkWorkspace.path(org.id, "services/categories", bid)}
      ],
      else: []
  end

  def legacy_loyalty_links(org, bid) do
    benefits =
      if NetworkWorkspace.loyalty?(org) do
        [
          {:network_certificates, NavigationItems.label(:network_certificates),
           FinanceNavigation.catalog_path(org.id, "certificate", bid)},
          {:network_passes, NavigationItems.label(:network_passes),
           FinanceNavigation.catalog_path(org.id, "pass", bid)}
        ]
      else
        []
      end

    if StudioNavigation.allowed_section?(org, "loyalty/promotions", :network_promotions),
      do:
        benefits ++
          [
            {:network_promotions, NavigationItems.label(:network_promotions),
             NetworkWorkspace.path(org.id, "loyalty/promotions", bid)}
          ],
      else: benefits
  end

  defp sales_channels(org, branch) do
    booking =
      if PublicationNavigation.enabled?(org) || org.role == :owner do
        [
          {:publication, NavigationItems.label(:publication),
           PublicationNavigation.path(org.id, branch)}
        ]
      else
        []
      end

    if org.role == :owner do
      booking ++
        [
          {:channel_site, NavigationItems.label(:channel_site),
           NetworkWorkspace.path(org.id, "channels/site", branch)},
          {:channel_app, NavigationItems.label(:channel_app),
           NetworkWorkspace.path(org.id, "channels/app", branch)}
        ]
    else
      booking
    end
  end

  defp finance_links(sections, org, branch) do
    Enum.map(sections, fn {key, label} ->
      {key, label, FinanceNavigation.path(org, key, branch)}
    end)
  end

  def journal(org, nil), do: "/panel/companies/#{org.id}"
  def journal(org, branch), do: "/panel/companies/#{org.id}/locations/#{branch.id}/journal"
end

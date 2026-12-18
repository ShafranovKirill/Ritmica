defmodule RitmicaWeb.WorkplaceSidebar.SidebarSections do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.DayOverviewLive
  alias RitmicaWeb.FinanceLive
  alias RitmicaWeb.ServiceNavigation
  alias RitmicaWeb.GroupsLive
  alias RitmicaWeb.GrowthLive
  alias RitmicaWeb.NetworkWorkspace
  alias RitmicaWeb.OperationsLive
  alias RitmicaWeb.PublicationLive
  alias RitmicaWeb.ReportWorkspace
  alias RitmicaWeb.StudioLive

  def nav_groups(%{operator: true}) do
    [
      {"building-2", gettext("Организации"),
       [{:organizations, gettext("Организации"), "/operator"}]},
      {"book-user", gettext("Контрагенты"),
       [{:counterparties, gettext("Контрагенты"), "/operator/counterparties"}]},
      {"plug", gettext("Интеграции"),
       [{:integrations, gettext("Интеграции"), "/operator/integrations"}]}
    ]
  end

  def nav_groups(%{organization: nil}) do
    [
      {"layout-dashboard", gettext("Рабочий кабинет"),
       [{:entry, gettext("Рабочий кабинет"), "/admin"}]}
    ]
  end

  def nav_groups(%{organization: org, branch: branch} = assigns) do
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

    {analytics, _payroll} = ReportWorkspace.navigation_sections(org)
    own_only = Ritmica.Permissions.own_only?(org)

    analytics_links =
      report_links(
        Keyword.take(analytics, [:branch_report, :personal_stats]),
        org.id,
        bid,
        assigns
      )

    analytics_links =
      if branch && DayOverviewLive.available?(org),
        do: [
          {:day_overview, gettext("Обзор дня"), DayOverviewLive.path(org.id, bid)}
          | analytics_links
        ],
        else: analytics_links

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
      {"calendar-days", journal_title, schedule_links},
      {"book-user", gettext("Клиенты"),
       clients ++ growth_links(crm, org.id, bid) ++ notifications},
      {"clipboard-list", gettext("Услуги"),
       if(branch && Ritmica.Permissions.available?(org, :edit_branch),
         do:
           ServiceNavigation.links(org, branch) ++
             current_shared_catalog(org, bid, assigns.section),
         else: shared_catalog(org, bid)
       )},
      {"clock", gettext("График работы"), if(pro_schedule, do: [], else: work_schedule)},
      {"gift", gettext("Лояльность"), loyalty_links(org, bid)},
      {"wallet", gettext("Финансы"),
       finance_links(FinanceLive.finance_sections(org), org.id, bid)},
      {"chart-no-axes-column-increasing",
       if(own_only, do: gettext("Моя статистика"), else: gettext("Аналитика")), analytics_links},
      {"megaphone", gettext("Продвижение"),
       sales_channels(org, bid) ++
         growth_links(
           Keyword.take(GrowthLive.advertising_sections(org), [:sources, :conversions]),
           org.id,
           bid
         )},
      {"building-2", gettext("Организация"), summaries(org, bid)},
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

  defp summaries(org, bid) do
    for {key, section, label, allowed} <- [
          {:network_report, :overview, gettext("Сводная аналитика"),
           NetworkWorkspace.reports?(org)},
          {:network_customers, :customers, gettext("Клиенты"),
           Ritmica.Permissions.available?(org, :network_customers)},
          {:network_records, :records, gettext("Реестр записей"),
           Ritmica.Permissions.available?(org, :network_records)}
        ],
        allowed,
        do: {key, label, NetworkWorkspace.path(org.id, section, bid)}
  end

  defp current_shared_catalog(org, bid, section)
       when section in [:network_services, :network_service_categories],
       do: shared_catalog(org, bid)

  defp current_shared_catalog(_, _, _), do: []

  def shared_catalog(org, bid) do
    if Ritmica.Permissions.available?(org, :network_catalog),
      do: [
        {:network_services, gettext("Общие услуги"),
         NetworkWorkspace.path(org.id, :services, bid)},
        {:network_service_categories, gettext("Общие категории"),
         NetworkWorkspace.path(org.id, "services/categories", bid)}
      ],
      else: []
  end

  def legacy_loyalty_links(org, bid) do
    benefits =
      if NetworkWorkspace.loyalty?(org) do
        [
          {:network_certificates, gettext("Общие сертификаты"),
           FinanceLive.catalog_path(org.id, "certificate", bid)},
          {:network_passes, gettext("Общие абонементы"),
           FinanceLive.catalog_path(org.id, "pass", bid)}
        ]
      else
        []
      end

    if StudioLive.allowed_section?(org, "loyalty/promotions", :network_promotions),
      do:
        benefits ++
          [
            {:network_promotions, gettext("Общие акции"),
             NetworkWorkspace.path(org.id, "loyalty/promotions", bid)}
          ],
      else: benefits
  end

  defp sales_channels(org, branch) do
    booking =
      cond do
        PublicationLive.enabled?(org) ->
          [{:publication, gettext("Онлайн-запись"), PublicationLive.path(org.id, branch)}]

        org.role == :owner ->
          [{:publication, gettext("Онлайн-запись"), StudioLive.availability_path(org.id, branch)}]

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

  def journal(org, nil), do: "/admin/organizations/#{org.id}"
  def journal(org, branch), do: "/admin/organizations/#{org.id}/branches/#{branch.id}/journal"
end

defmodule RitmicaWeb.BranchSettingsNavigation do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.{
    AdminFields,
    FinanceNavigation,
    GrowthNavigation,
    NetworkWorkspace,
    OperationsNavigation,
    PublicationNavigation,
    StoreNavigation,
    StudioNavigation
  }

  def groups(org, bid) do
    for {name, _, icon, links} <- sections(org, bid), do: {name, icon, links}
  end

  def active(org, bid, current) do
    Enum.find_value(sections(org, bid), fn {_, title, _, links} ->
      if List.keymember?(links, current, 0) do
        %{
          title: title,
          overview_path: StudioNavigation.path(org.id, :settings_index, bid),
          current: current,
          links: links
        }
      end
    end)
  end

  defp sections(org, bid) do
    settings =
      if org.mode == :master, do: gettext("Настройки мастера"), else: gettext("Настройки локации")

    network = fn section -> NetworkWorkspace.path(org.id, section, bid) end
    owner = org.role == :owner
    payments = network.(:payments)
    benefits = FinanceNavigation.benefit_sections(org) != []

    [
      {if(org.mode == :master, do: gettext("Мастер"), else: gettext("Моя локация")), settings,
       "building-2",
       [
         {"branches", settings,
          StudioNavigation.path(
            org.id,
            "branches",
            bid,
            if(org.mode == :master, do: %{"via" => "settings"}, else: %{})
          ),
          (org.mode != :master || owner) &&
            StudioNavigation.allowed_section?(org, "branches", :settings)},
         {"spaces", gettext("Пространства"), StudioNavigation.path(org.id, "spaces", bid),
          StudioNavigation.allowed_section?(org, "spaces", :settings)}
       ]},
      {gettext("Компания"), gettext("Настройки компании"), "building-2",
       [
         {:network_profile, gettext("Профиль компании"), network.("settings/profile"),
          StudioNavigation.allowed_section?(org, "profile", :network_profile)},
         {:network_branches, gettext("Локации"), network.(:branches),
          org.mode != :master &&
            StudioNavigation.allowed_section?(org, "branches", :network_branches)}
       ]},
      {gettext("Команда"), gettext("Настройки команды"), "users-round",
       [
         {:network_team, gettext("Сотрудники"), network.(:team), owner},
         {:network_roles, gettext("Роли и права доступа"), network.("team/roles"),
          StudioNavigation.allowed_section?(org, "team/roles", :network_roles)}
       ]},
      {gettext("Онлайн-запись"), gettext("Настройки онлайн-записи"), "calendar-days",
       booking_settings(org, bid)},
      {gettext("Уведомления"), gettext("Настройки уведомлений"), "megaphone",
       [
         {:notification_rules, gettext("Каналы и события"),
          StudioNavigation.path(org.id, "notifications", bid),
          Keyword.has_key?(OperationsNavigation.sections(org), :notifications)},
         {:campaign_channels, gettext("Маркетинговые рассылки"),
          StudioNavigation.path(org.id, "campaigns", bid),
          Keyword.has_key?(GrowthNavigation.crm_sections(org), :campaigns)}
       ]},
      {gettext("Лояльность"), gettext("Настройки лояльности"), "gift",
       [
         {:pass_types, gettext("Виды абонементов"),
          FinanceNavigation.path(org.id, :types, bid, %{"kind" => "pass"}), benefits},
         {:certificate_types, gettext("Виды сертификатов"),
          FinanceNavigation.path(org.id, :types, bid, %{"kind" => "certificate"}), benefits}
       ]},
      {gettext("Финансы"), gettext("Настройки финансов"), "wallet",
       [
         {:stores, gettext("Касса и платежи"), StoreNavigation.path(org.id, bid),
          StoreNavigation.available?(org)},
         {:prepayment, gettext("Предоплата услуг"),
          StudioNavigation.path(org.id, "prepayment", bid),
          Keyword.has_key?(FinanceNavigation.finance_sections(org), :checkout)},
         {:network_payments, gettext("Правила возвратов"), payments,
          owner && :payments in org.enabled_blocks}
       ]},
      {gettext("Интеграции"), gettext("Настройки интеграций"), "plug",
       [
         {:connections, gettext("Рекламные подключения"),
          GrowthNavigation.path(org.id, :connections, bid),
          Keyword.has_key?(GrowthNavigation.advertising_sections(org), :connections)}
       ]},
      {gettext("Служебное"), gettext("Служебные настройки"), "clipboard-list",
       [
         {:audit, gettext("История изменений"), OperationsNavigation.path(org.id, :audit, bid),
          Keyword.has_key?(OperationsNavigation.sections(org), :audit)}
       ]}
    ]
    |> Enum.flat_map(fn {name, title, icon, entries} ->
      case for({key, label, url, true} <- entries, do: {key, label, url}) do
        [] -> []
        links -> [{name, title, icon, links}]
      end
    end)
  end

  defp booking_settings(org, bid) do
    [
      {:booking_settings, gettext("Страница"), PublicationNavigation.settings_path(org.id, bid),
       org.role == :owner && PublicationNavigation.enabled?(org)},
      {:online_availability, gettext("Правила записи и отмены"),
       StudioNavigation.availability_path(org.id, bid, %{"via" => "settings"}),
       org.role == :owner},
      {"languages", gettext("Языки"),
       StudioNavigation.path(org.id, "languages", bid, %{"via" => "settings"}),
       StudioNavigation.allowed_section?(org, "languages", :settings)}
    ]
  end

  attr(:section, :map, required: true)

  def back(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.action_link navigate={@section.overview_path} variant="outline" class="settings-back"
      aria-label={gettext("Все настройки")} title={gettext("Все настройки")}>
      <RitmicaWeb.SidebarControls.icon name="arrow-left" />
    </RitmicaWeb.WorkplaceControls.action_link>
    """
  end

  attr(:to, :string, required: true)
  attr(:label, :string, default: nil)

  def settings_link(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.action_link navigate={@to} variant="outline" aria-label={@label}>
      {gettext("Настройки")}
    </RitmicaWeb.WorkplaceControls.action_link>
    """
  end

  attr(:section, :map, required: true)

  def tabs(assigns) do
    ~H"""
    <AdminFields.header_tabs id="branch-settings-tabs" label={@section.title}>
      <.link :for={{key, label, path} <- @section.links} navigate={path} aria-current={if key == @section.current, do: "page"}>
        {label}
      </.link>
    </AdminFields.header_tabs>
    """
  end
end

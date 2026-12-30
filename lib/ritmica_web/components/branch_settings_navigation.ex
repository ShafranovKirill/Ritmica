defmodule RitmicaWeb.BranchSettingsNavigation do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.NavigationItems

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
      if org.mode == :master,
        do: NavigationItems.label(:master_settings),
        else: NavigationItems.label(:branches)

    network = fn section -> NetworkWorkspace.path(org.id, section, bid) end
    owner = org.role == :owner
    payments = network.(:payments)
    benefits = FinanceNavigation.benefit_sections(org) != []

    [
      {if(org.mode == :master, do: :master, else: :my_location), settings,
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
         {"spaces", NavigationItems.label(:spaces), StudioNavigation.path(org.id, "spaces", bid),
          StudioNavigation.allowed_section?(org, "spaces", :settings)}
       ]},
      {:company, gettext("Настройки компании"),
       [
         {:network_profile, NavigationItems.label(:network_profile), network.("settings/profile"),
          StudioNavigation.allowed_section?(org, "profile", :network_profile)},
         {:network_branches, NavigationItems.label(:network_branches), network.(:branches),
          org.mode != :master &&
            StudioNavigation.allowed_section?(org, "branches", :network_branches)}
       ]},
      {:team, gettext("Настройки команды"),
       [
         {:network_team, NavigationItems.label(:network_team), network.(:team), owner},
         {:network_roles, NavigationItems.label(:network_roles), network.("team/roles"),
          StudioNavigation.allowed_section?(org, "team/roles", :network_roles)}
       ]},
      {:publication, gettext("Настройки онлайн-записи"), booking_settings(org, bid)},
      {:notifications, gettext("Настройки уведомлений"),
       [
         {:notification_rules, NavigationItems.label(:notification_rules),
          StudioNavigation.path(org.id, "notifications", bid),
          Keyword.has_key?(OperationsNavigation.sections(org), :notifications)},
         {:campaign_channels, NavigationItems.label(:campaign_channels),
          StudioNavigation.path(org.id, "campaigns", bid),
          Keyword.has_key?(GrowthNavigation.crm_sections(org), :campaigns)}
       ]},
      {:benefits, gettext("Настройки лояльности"),
       [
         {:pass_types, NavigationItems.label(:pass_types),
          FinanceNavigation.path(org.id, :types, bid, %{"kind" => "pass"}), benefits},
         {:certificate_types, NavigationItems.label(:certificate_types),
          FinanceNavigation.path(org.id, :types, bid, %{"kind" => "certificate"}), benefits}
       ]},
      {:finance, gettext("Настройки финансов"),
       [
         {:stores, NavigationItems.label(:stores), StoreNavigation.path(org.id, bid),
          StoreNavigation.available?(org)},
         {:prepayment, NavigationItems.label(:prepayment),
          StudioNavigation.path(org.id, "prepayment", bid),
          Keyword.has_key?(FinanceNavigation.finance_sections(org), :checkout)},
         {:network_payments, NavigationItems.label(:network_payments), payments,
          owner && :payments in org.enabled_blocks}
       ]},
      {:integrations, gettext("Настройки интеграций"),
       [
         {:connections, NavigationItems.label(:connections),
          GrowthNavigation.path(org.id, :connections, bid),
          Keyword.has_key?(GrowthNavigation.advertising_sections(org), :connections)}
       ]},
      {:administration, gettext("Служебные настройки"),
       [
         {:audit, NavigationItems.label(:audit), OperationsNavigation.path(org.id, :audit, bid),
          Keyword.has_key?(OperationsNavigation.sections(org), :audit)}
       ]}
    ]
    |> Enum.flat_map(fn {group, title, entries} ->
      case for({key, label, url, true} <- entries, do: {key, label, url}) do
        [] -> []
        links -> [{NavigationItems.label(group), title, NavigationItems.icon(group), links}]
      end
    end)
  end

  defp booking_settings(org, bid) do
    [
      {:booking_settings, NavigationItems.label(:booking_settings),
       PublicationNavigation.settings_path(org.id, bid),
       org.role == :owner && PublicationNavigation.enabled?(org)},
      {:online_availability, NavigationItems.label(:online_availability),
       StudioNavigation.availability_path(org.id, bid, %{"via" => "settings"}),
       org.role == :owner},
      {"languages", NavigationItems.label(:languages),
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
      <:tab :for={{key, label, path} <- @section.links} key={key} label={label}
        navigate={path} current={key == @section.current} />
    </AdminFields.header_tabs>
    """
  end
end

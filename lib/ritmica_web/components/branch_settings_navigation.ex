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
        booking = current in [:booking_settings, :online_availability, "languages"]

        %{
          title: title,
          current: current,
          links: links,
          booking:
            if(booking && bid && PublicationNavigation.enabled?(org),
              do: %{
                status:
                  PublicationNavigation.settings_path(org.id, bid) <> "#booking-status-and-link",
                related: booking_related(org, bid)
              }
            ),
          local:
            current in [
              :booking_settings,
              :online_availability,
              "languages",
              :notification_rules,
              :campaign_channels
            ]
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

  defp booking_related(org, bid) do
    via = %{"via" => "booking"}

    for {true, label, href} <- [
          {StudioNavigation.allowed_section?(org, "branches", :settings),
           gettext("Настройки локации"), StudioNavigation.path(org.id, "branches", bid, via)},
          {Ritmica.Permissions.available?(org, :catalog) &&
             StudioNavigation.allowed_section?(org, "services", :settings), gettext("Услуги"),
           StudioNavigation.path(org.id, "services", bid, via)},
          {org.mode != :master && StudioNavigation.allowed_section?(org, "team", :network_team),
           gettext("Сотрудники"), NetworkWorkspace.path(org.id, :team, bid, via)},
          {StudioNavigation.allowed_section?(org, "profile", :network_profile),
           gettext("Профиль компании"),
           NetworkWorkspace.path(org.id, "settings/profile", bid, via)}
        ],
        do: {label, href}
  end

  attr(:to, :string, required: true)
  attr(:label, :string, default: nil)

  def settings_link(assigns) do
    ~H"""
    <.link navigate={@to} class="work-button work-outline" aria-label={@label}>
      {gettext("Настройки")}
    </.link>
    """
  end

  attr(:section, :map, required: true)

  def tabs(assigns) do
    ~H"""
    <AdminFields.header_tabs :if={!@section.local} id="branch-settings-tabs" label={@section.title}>
      <.link :for={{key, label, path} <- @section.links} navigate={path} aria-current={if key == @section.current, do: "page"}>
        {label}
      </.link>
    </AdminFields.header_tabs>
    """
  end

  attr(:section, :any, required: true)
  slot(:inner_block, required: true)

  def local_layout(%{section: %{local: true}} = assigns) do
    {_, label, _} = List.keyfind(assigns.section.links, assigns.section.current, 0)
    assigns = assign(assigns, label: label, booking: Map.get(assigns.section, :booking))

    ~H"""
    <div class="settings-section-container">
      <div class="settings-section-layout">
        <nav id="settings-section-nav" aria-label={@section.title} phx-hook="SettingsSectionNavigation">
          <SaladUI.Button.button
            id="settings-section-toggle"
            class="work-button work-outline settings-section-toggle"
            type="button"
            variant="outline"
            aria-controls="settings-section-links"
            aria-expanded="false"
            {%{popovertarget: "settings-section-links"}}
          >
            <span>{@label}</span>
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor"
              stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
              <use href="#ritmica-icon-chevron-down" />
            </svg>
          </SaladUI.Button.button>
          <SaladUI.Menu.menu id="settings-section-links" class="settings-section-links" popover="auto">
            <a :if={@booking} class="booking-navigation-status"
              href={if(@section.current == :booking_settings, do: "#booking-status-and-link", else: @booking.status)}>
              {gettext("Статус и ссылка")}
            </a>
            <p :if={@booking} class="booking-navigation-label">{gettext("Настройка")}</p>
            <.link :for={{key, label, path} <- @section.links} navigate={path} aria-current={if key == @section.current, do: "page"}>
              {label}
            </.link>
            <p :if={@booking && @booking.related != []} class="booking-navigation-label">{gettext("Связанные данные")}</p>
            <.link :for={{label, href} <- (@booking && @booking.related) || []} navigate={href}>{label}</.link>
          </SaladUI.Menu.menu>
        </nav>
        <div class="settings-section-content admin-stack">{render_slot(@inner_block)}</div>
      </div>
    </div>
    """
  end

  def local_layout(assigns) do
    ~H"""
    {render_slot(@inner_block)}
    """
  end
end

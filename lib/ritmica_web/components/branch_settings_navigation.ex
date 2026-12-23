defmodule RitmicaWeb.BranchSettingsNavigation do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.{
    AdminFields,
    GrowthNavigation,
    NetworkWorkspace,
    OperationsNavigation,
    PublicationNavigation,
    StoreNavigation,
    StudioNavigation
  }

  def groups(org, bid, via \\ "settings") do
    network = fn section -> NetworkWorkspace.path(org.id, section, bid) end
    owner = org.role == :owner
    payments = network.(:payments)

    [
      {gettext("Моя локация"), "building-2",
       [
         {"branches", gettext("Настройки локации"),
          StudioNavigation.path(org.id, "branches", bid),
          org.mode != :master && StudioNavigation.allowed_section?(org, "branches", :settings)},
         {"spaces", gettext("Пространства"), StudioNavigation.path(org.id, "spaces", bid),
          StudioNavigation.allowed_section?(org, "spaces", :settings)}
       ]},
      {gettext("Компания"), "building-2",
       [
         {:network_profile, gettext("Профиль компании"), network.("settings/profile"),
          StudioNavigation.allowed_section?(org, "profile", :network_profile)},
         {:network_branches, gettext("Локации"), network.(:branches),
          org.mode != :master &&
            StudioNavigation.allowed_section?(org, "branches", :network_branches)}
       ]},
      {gettext("Команда"), "users-round",
       [
         {:network_team, gettext("Сотрудники"), network.(:team), owner},
         {:network_roles, gettext("Роли и права доступа"), network.("team/roles"),
          StudioNavigation.allowed_section?(org, "team/roles", :network_roles)}
       ]},
      {gettext("Онлайн-запись"), "calendar-days", booking_settings(org, bid, via)},
      {gettext("Финансы"), "wallet",
       [
         {:stores, gettext("Касса и платежи"), StoreNavigation.path(org.id, bid),
          StoreNavigation.available?(org)},
         {:network_payments, gettext("Правила оплаты и возвратов"), payments,
          owner && :payments in org.enabled_blocks}
       ]},
      {gettext("Интеграции"), "plug",
       [
         {:connections, gettext("Рекламные подключения"),
          GrowthNavigation.path(org.id, :connections, bid),
          Keyword.has_key?(GrowthNavigation.advertising_sections(org), :connections)}
       ]},
      {gettext("Служебное"), "clipboard-list",
       [
         {:audit, gettext("История изменений"), OperationsNavigation.path(org.id, :audit, bid),
          Keyword.has_key?(OperationsNavigation.sections(org), :audit)}
       ]}
    ]
    |> Enum.flat_map(fn {title, icon, entries} ->
      case for({key, label, url, true} <- entries, do: {key, label, url}) do
        [] -> []
        links -> [{title, icon, links}]
      end
    end)
  end

  defp booking_settings(org, bid, via) do
    [
      {:online_availability, gettext("Правила записи"),
       StudioNavigation.availability_path(org.id, bid, %{"via" => via}), org.role == :owner},
      {:cancellation, gettext("Правила отмены"),
       NetworkWorkspace.path(org.id, :payments, bid, %{"via" => via}), org.role == :owner},
      {"languages", gettext("Языки"),
       StudioNavigation.path(org.id, "languages", bid, %{"via" => via}),
       StudioNavigation.allowed_section?(org, "languages", :settings)}
    ]
  end

  attr(:org, :map, required: true)
  attr(:branch_id, :integer, required: true)
  attr(:current, :any, required: true)

  def booking_tabs(assigns) do
    %{org: org, branch_id: bid} = assigns
    via = %{"via" => "booking"}

    related =
      if org.role == :owner do
        [
          {"branches", gettext("Настройки локации"),
           StudioNavigation.path(org.id, "branches", bid, via)},
          {"services", gettext("Услуги"), StudioNavigation.path(org.id, "services", bid, via)},
          {:network_team, gettext("Сотрудники"), NetworkWorkspace.path(org.id, :team, bid, via)},
          {:network_profile, gettext("Профиль компании"),
           NetworkWorkspace.path(org.id, "settings/profile", bid, via)}
        ]
        |> Enum.reject(fn {key, _, _} -> key == :network_team && org.mode == :master end)
      else
        []
      end

    settings =
      for {key, label, path, true} <- booking_settings(org, bid, "booking"),
          do: {key, label, path}

    links =
      [{:publication, gettext("Страница"), PublicationNavigation.path(org.id, bid)}] ++
        settings ++ related

    assigns = assign(assigns, links: links)

    ~H"""
    <AdminFields.header_tabs :if={length(@links) > 1} id="booking-tabs" class="booking-tabs" label={gettext("Онлайн-запись")}>
      <.link :for={{key, label, path} <- @links} navigate={path} aria-current={if key == @current, do: "page"}>
        {label}
      </.link>
    </AdminFields.header_tabs>
    """
  end

  attr(:org, :map, required: true)
  attr(:branch_id, :integer, default: nil)

  def back(assigns) do
    ~H"""
    <AdminFields.back_link navigate={StudioNavigation.path(@org.id, :settings_index, @branch_id)}
      label={gettext("Назад к настройкам")} />
    """
  end

  attr(:org, :map, required: true)
  attr(:branch_id, :integer, default: nil)
  attr(:current, :any, required: true)

  def tabs(assigns) do
    links =
      Enum.find_value(groups(assigns.org, assigns.branch_id), [], fn {_, _, links} ->
        if List.keymember?(links, assigns.current, 0), do: links
      end)

    assigns = assign(assigns, links: links)

    ~H"""
    <AdminFields.header_tabs :if={length(@links) > 1} id="branch-settings-tabs" label={gettext("Настройки")}>
      <.link :for={{key, label, path} <- @links} navigate={path} aria-current={if key == @current, do: "page"}>
        {label}
      </.link>
    </AdminFields.header_tabs>
    """
  end
end

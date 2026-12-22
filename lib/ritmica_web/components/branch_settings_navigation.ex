defmodule RitmicaWeb.BranchSettingsNavigation do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.{
    GrowthNavigation,
    NetworkWorkspace,
    OperationsNavigation,
    StoreNavigation,
    StudioNavigation
  }

  def groups(org, bid) do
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
      {gettext("Онлайн-запись"), "calendar-days",
       [
         {:online_availability, gettext("Правила записи"),
          StudioNavigation.availability_path(org.id, bid), owner},
         {:cancellation, gettext("Правила отмены"),
          NetworkWorkspace.path(org.id, :payments, bid, %{"via" => "booking"}), owner}
       ]},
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

  attr(:org, :map, required: true)
  attr(:branch_id, :integer, default: nil)
  attr(:current, :any, required: true)

  def tabs(assigns) do
    links =
      Enum.find_value(groups(assigns.org, assigns.branch_id), [], fn {_, _, links} ->
        if List.keymember?(links, assigns.current, 0), do: links
      end)

    assigns = assign(assigns, :links, links)

    ~H"""
    <div class="admin-stack">
      <.link navigate={StudioNavigation.path(@org.id,:settings_index,@branch_id)} class="work-inline-link">
        <span aria-hidden="true">←</span> {gettext("Назад к настройкам")}
      </.link>
      <nav :if={length(@links) > 1} id="branch-settings-tabs" class="admin-tabs" aria-label={gettext("Настройки")}>
        <.link :for={{key, label, path} <- @links} navigate={path} aria-current={if key == @current, do: "page"}>
          {label}
        </.link>
      </nav>
    </div>
    """
  end
end

defmodule RitmicaWeb.BranchPanelUI do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  def build(panel, destinations, org) do
    by_key = Map.new(destinations, fn {key, label, path} -> {key, {label, path}} end)

    favorites =
      for key <- panel.prefs.favorites,
          {label, path} <- List.wrap(by_key[key]),
          do: {key, label, path}

    path = fn key -> if item = by_key[key], do: elem(item, 1) end
    journal = path.("journal")

    shortcuts =
      [
        {"work_schedule", "calendar-range", gettext("График сотрудников"),
         path.("work_schedule")},
        {"new_booking", "plus", gettext("Записать на услугу"),
         if(journal && org.role != :performer && Ritmica.Permissions.available?(org, :book),
           do: journal <> "?new=1"
         )},
        {"groups", "users-round", gettext("Групповые занятия"), path.("groups")},
        {"personal_schedule", "calendar-days", gettext("Персональные занятия"),
         path.("personal_schedule")}
      ]
      |> Enum.reject(&is_nil(elem(&1, 3)))

    Map.merge(panel, %{
      favorites: favorites,
      journal: journal,
      shortcuts: shortcuts
    })
  end

  attr(:enabled, :boolean, required: true)

  def toggle(assigns) do
    ~H"""
    <div class="work-preference-row">
      <div class="work-segments" role="group" aria-label={gettext("Боковая панель")}>
        <SaladUI.Button.button :for={{quick, label} <- [{false, gettext("Обычная панель")}, {true, gettext("Быстрая панель")}]}
          type="button" aria-pressed={to_string(@enabled == quick)}
          phx-target="#workplace-sidebar" phx-click="panel-toggle" phx-value-enabled={to_string(quick)}>
          {label}
        </SaladUI.Button.button>
      </div>
    </div>
    """
  end

  attr(:panel, :map, required: true)

  def navigation(assigns) do
    panel = assigns.panel
    journal_active = panel.journal != nil && panel.current == "journal"
    shortcut_active = List.keymember?(panel.shortcuts, panel.current, 0)

    assigns =
      assign(
        assigns,
        journal_active: journal_active,
        favorites_active:
          !journal_active && !shortcut_active &&
            List.keymember?(panel.favorites, panel.current, 0)
      )

    ~H"""
    <nav id="work-sidebar-nav" class="branch-quick-panel" aria-label={gettext("Быстрая панель")}>
      <div :if={@panel.shortcuts != []} class="branch-panel-grid">
        <.link :for={{key, icon, label, path} <- @panel.shortcuts} navigate={path} class="branch-panel-shortcut" aria-label={label} title={label}
          aria-current={if key == @panel.current, do: "page"}>
          <.icon name={icon} />
          <span><span :for={line <- String.split(label, " ", parts: 2)}>{line}</span></span>
        </.link>
      </div>
      <div :if={@panel.journal} id="work-nav-journal" class="work-nav-group">
        <.link navigate={@panel.journal} class="work-nav-item branch-panel-journal"
          aria-label={gettext("Журнал записей")} aria-current={if @journal_active, do: "page"} data-tooltip={gettext("Журнал записей")}>
          <.icon name="clipboard-list" /><span class="work-nav-label">{gettext("Журнал записей")}</span>
        </.link>
      </div>
      <div id="work-nav-favorites" class={["work-nav-group", @favorites_active && "is-active"]}>
        <RitmicaWeb.Disclosure.section class="branch-panel-section work-nav-disclosure" open={@favorites_active} trigger_class="work-nav-item branch-panel-heading" role="group" aria-label={gettext("Избранное")}>
          <:title><span class="branch-panel-group-icon" aria-hidden="true"><.icon name="pin" /></span><span class="work-nav-label">{gettext("Избранное")}</span></:title>
          <div class="work-nav-children" data-flyout-title={gettext("Избранное")}>
            <p :if={@panel.favorites == []} class="branch-panel-empty">{gettext("Избранных вкладок пока нет.")}</p>
            <div :for={{key, label, path} <- @panel.favorites} class="branch-panel-favorite">
              <.link navigate={path} aria-current={if @favorites_active && key == @panel.current, do: "page"}>{label}</.link>
              <button type="button" class="branch-panel-remove"
                data-panel-remove={key} phx-value-key={key} phx-target="#workplace-sidebar" phx-click="panel-remove"
                aria-label={gettext("Убрать из избранного: %{name}", name: label)} title={gettext("Убрать из избранного")}>
                <.favorite_icon />
              </button>
            </div>
          </div>
        </RitmicaWeb.Disclosure.section>
      </div>
      <SaladUI.Button.button id="branch-panel-all-sections" type="button" variant="outline" class="work-nav-item"
        aria-label={gettext("Все разделы")} data-tooltip={gettext("Все разделы")}
        phx-target="#workplace-sidebar" phx-click="panel-toggle" phx-value-enabled="false">
        <.icon name="list-checks" /><span class="work-nav-label">{gettext("Все разделы")}</span>
      </SaladUI.Button.button>
    </nav>
    """
  end

  attr(:filled, :boolean, default: true)

  def favorite_icon(assigns) do
    ~H"""
    <svg class="favorite-star-icon" aria-hidden="true" width="23" height="23" viewBox="0 0 24 24"
      fill={if @filled, do: "currentColor", else: "none"} stroke="currentColor"
      stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">
      <path d="M11.1 3.5a1 1 0 0 1 1.8 0l2.4 4.9 5.4.8a1 1 0 0 1 .6 1.7l-3.9 3.8.9 5.4a1 1 0 0 1-1.5 1l-4.8-2.5-4.8 2.5a1 1 0 0 1-1.5-1l.9-5.4-3.9-3.8a1 1 0 0 1 .6-1.7l5.4-.8Z" />
    </svg>
    """
  end

  defp icon(assigns) do
    ~H"""
    <svg aria-hidden="true" width="21" height="21" fill="none" stroke="currentColor"
      stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><use href={"/work-assets/vendor/lucide.svg#" <> @name} /></svg>
    """
  end

  attr(:current, :string, required: true)
  attr(:favorites, :list, required: true)

  def star(assigns) do
    active = assigns.current in assigns.favorites
    label = if active, do: gettext("Убрать из избранного"), else: gettext("Добавить в избранное")
    assigns = assign(assigns, active: active, label: label)

    ~H"""
    <.portal id="branch-panel-star-portal" target="#branch-panel-header" container="span">
      <SaladUI.Button.button id="branch-panel-star" type="button" variant="outline"
        class={if @current == "journal", do: "journal-control journal-icon-control", else: "branch-header-star"} phx-click="panel-favorite" phx-target="#workplace-sidebar"
        phx-value-key={@current} phx-value-selected={to_string(!@active)}
        aria-pressed={to_string(@active)} aria-label={@label} data-tooltip={@label}>
        <.favorite_icon filled={@active} />
      </SaladUI.Button.button>
    </.portal>
    """
  end
end

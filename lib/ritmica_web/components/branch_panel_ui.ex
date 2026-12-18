defmodule RitmicaWeb.BranchPanelUI do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  def build(panel, destinations, actor, org, branch) do
    by_key = Map.new(destinations, fn {key, label, path} -> {key, {label, path}} end)

    favorites =
      for key <- panel.prefs.favorites,
          {label, path} <- List.wrap(by_key[key]),
          do: {key, label, path}

    path = fn key -> if item = by_key[key], do: elem(item, 1) end
    schedule = if Ritmica.Permissions.available?(org, :catalog), do: path.("work_schedule")
    journal = path.("journal")

    staff_journal =
      if org.role in [:owner, :admin] && Ritmica.Permissions.available?(org, :catalog),
        do: journal

    shortcuts =
      [
        {"clipboard-list", gettext("Список услуг"), path.("services")},
        {"plus", gettext("Записать на услугу"),
         if(journal && org.role != :performer, do: journal <> "?new=1")},
        {"calendar-range", gettext("Расписание сотрудников"), schedule},
        {"book-user", gettext("Список клиентов"), path.("clients")}
      ]
      |> Enum.reject(&is_nil(elem(&1, 2)))

    Map.merge(panel, %{
      favorites: favorites,
      shortcuts: shortcuts,
      staff_journal: staff_journal,
      staff: if(staff_journal, do: staff(actor, org.id, branch.id), else: [])
    })
  end

  defp staff(actor, org, branch) do
    case Ritmica.Catalog.branch_performers(actor, org, branch) do
      {:ok, people} -> Enum.reject(people, &(&1.archived || &1.dismissed))
      _ -> []
    end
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
  slot(:top)

  def navigation(assigns) do
    ~H"""
    <nav id="work-sidebar-nav" class="branch-quick-panel" aria-label={gettext("Быстрая панель")}>
      {render_slot(@top)}
      <div class="work-nav-group">
        <RitmicaWeb.Disclosure.section class="branch-panel-section work-nav-disclosure" open trigger_class="work-nav-item branch-panel-heading">
          <:title><span class="branch-panel-group-icon" aria-hidden="true"><.icon name="pin" /></span><span class="work-nav-label">{gettext("Избранное")}</span></:title>
          <div class="work-nav-children">
            <p :if={@panel.favorites == []} class="branch-panel-empty">{gettext("Избранных вкладок пока нет.")}</p>
            <div :for={{key, label, path} <- @panel.favorites} class="branch-panel-favorite">
              <.link navigate={path} aria-current={if key == @panel.current, do: "page"}>{label}</.link>
              <button type="button" class="branch-panel-remove"
                data-panel-remove={key} phx-value-key={key} phx-target="#workplace-sidebar" phx-click="panel-remove"
                aria-label={gettext("Убрать из избранного: %{name}", name: label)} title={gettext("Убрать из избранного")}>
                <.favorite_icon />
              </button>
            </div>
          </div>
        </RitmicaWeb.Disclosure.section>
      </div>
      <div :if={@panel.staff_journal} class="work-nav-group">
        <RitmicaWeb.Disclosure.section class="branch-panel-section work-nav-disclosure" trigger_class="work-nav-item branch-panel-heading">
          <:title><span class="branch-panel-group-icon" aria-hidden="true"><.icon name="users-round" /></span><span class="work-nav-label">{gettext("Сотрудники")}</span></:title>
          <div class="work-nav-children">
            <p :if={@panel.staff == []} class="branch-panel-empty">{gettext("В локации пока нет сотрудников.")}</p>
            <.link :for={person <- @panel.staff} class="branch-panel-person"
              navigate={@panel.staff_journal <> "?" <> URI.encode_query(%{"view" => "week", "staff" => person.id})}>{person.name}</.link>
          </div>
        </RitmicaWeb.Disclosure.section>
      </div>
      <div :if={@panel.shortcuts != []} class="branch-panel-grid">
        <.link :for={{icon, label, path} <- @panel.shortcuts} navigate={path} class="branch-panel-shortcut" aria-label={label} title={label}>
          <.icon name={icon} />
          <span><span :for={line <- String.split(label, " ", parts: 2)}>{line}</span></span>
        </.link>
      </div>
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

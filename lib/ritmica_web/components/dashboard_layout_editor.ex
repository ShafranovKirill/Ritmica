defmodule RitmicaWeb.DashboardLayoutEditor do
  @moduledoc false
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext

  alias Ritmica.Reports.LayoutOptions
  alias RitmicaWeb.WorkplaceControls

  @impl true
  def update(assigns, socket) do
    branch = Map.get(assigns, :branch_id)

    available =
      if branch do
        LayoutOptions.available_branch_widgets(assigns.available_widgets)
      else
        LayoutOptions.catalog(:widgets)
      end

    scope = {assigns.actor, assigns.org_id, branch, available}
    new_scope? = socket.assigns[:scope] != scope
    socket = socket |> assign(assigns) |> assign(branch_id: branch, available: available)

    if new_scope? do
      case read_layout(socket.assigns) do
        {:ok, layout} ->
          notify_widgets(socket, layout)
          {:ok, assign(socket, scope: scope, layout: layout, draft: nil, error: nil)}

        {:error, _} ->
          {:ok, assign(socket, scope: scope, layout: nil, draft: nil, error: nil)}
      end
    else
      {:ok, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class="dashboard-layout">
      <%= if @layout do %>
        <div class="dashboard-layout-toolbar">
          <RitmicaWeb.WorkplaceControls.button id={@id <> "-trigger"} type="button" variant="outline"
            aria-haspopup="dialog" phx-click="edit" phx-target={@myself}>
            {title(@branch_id)}
          </RitmicaWeb.WorkplaceControls.button>
        </div>
        {render_slot(@inner_block, visible_layout(@layout, @branch_id, @available))}
        <WorkplaceControls.dialog :if={@draft} id={@id <> "-dialog"} phx-hook="GroupSheet"
          data-return-focus={@id <> "-trigger"} class="work-card work-confirm studio-create-dialog dashboard-layout-dialog"
          aria-labelledby={@id <> "-title"}>
          <header class="studio-create-dialog-header">
            <h2 id={@id <> "-title"}>{title(@branch_id)}</h2>
            <SaladUI.Button.button type="button" variant="outline" class="ritmica-dialog-close" data-group-close
              aria-label={gettext("Закрыть")} phx-click="cancel" phx-target={@myself}></SaladUI.Button.button>
          </header>
          <div class="dashboard-layout-sections">
            <fieldset :for={{kind, heading} <- sections(@branch_id)} class="dashboard-layout-fieldset">
              <legend>{heading}</legend>
              <% selected = Map.fetch!(@draft, kind) %>
              <div id={"#{@id}-order-#{kind}"} class="order-list" phx-hook="DashboardOrder" phx-target={@myself} data-kind={kind}>
                <SaladUI.Card.card :for={item <- selected ++ (catalog(kind, assigns) -- selected)} id={"#{@id}-#{kind}-#{item}"} class="order-card dashboard-layout-row shadow-none" data-layout-item={item} data-enabled={to_string(item in selected)}>
                  <RitmicaWeb.OrderGrip.grip :if={item in selected} data-layout-grip label={"#{gettext("Переместить")} · #{label(item)}"} />
                  <SaladUI.Label.label class="dashboard-layout-choice">
                    <SaladUI.Checkbox.checkbox value={item in selected} phx-click="toggle" phx-target={@myself}
                      phx-value-kind={kind} phx-value-item={item} />
                    {label(item)}
                  </SaladUI.Label.label>
                  <RitmicaWeb.WorkplaceControls.button :if={item in selected && kind == :widgets && is_nil(@branch_id)} type="button" variant="outline" class="dashboard-layout-width"
                      phx-click="width" phx-target={@myself} phx-value-item={item}
                      aria-label={"#{gettext("Половина ширины")} · #{label(item)}"} aria-pressed={to_string(item in @draft.compact_widgets)}>
                      {if item in @draft.compact_widgets, do: gettext("Половина ширины"), else: gettext("Вся ширина")}
                    </RitmicaWeb.WorkplaceControls.button>
                </SaladUI.Card.card>
              </div>
            </fieldset>
          </div>
          <RitmicaWeb.WorkplaceControls.alert :if={@error} kind="error">{@error}</RitmicaWeb.WorkplaceControls.alert>
          <footer class="dashboard-layout-footer">
            <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="reset" phx-target={@myself}>
              {gettext("По умолчанию")}
            </RitmicaWeb.WorkplaceControls.button>
            <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="cancel" phx-target={@myself}>
              {gettext("Отмена")}
            </RitmicaWeb.WorkplaceControls.button>
            <RitmicaWeb.WorkplaceControls.button type="button" variant="primary" phx-click="save" phx-target={@myself}>
              {gettext("Сохранить")}
            </RitmicaWeb.WorkplaceControls.button>
          </footer>
        </WorkplaceControls.dialog>
      <% end %>
    </section>
    """
  end

  @impl true
  def handle_event("edit", _, %{assigns: a} = socket),
    do: draft(socket, visible_layout(a.layout, a.branch_id, a.available))

  def handle_event("cancel", _, socket), do: draft(socket, nil)
  def handle_event(_, _, %{assigns: %{draft: nil}} = socket), do: {:noreply, socket}

  def handle_event("reset", _, %{assigns: %{branch_id: id} = a} = socket) when not is_nil(id),
    do: draft(socket, %{widgets: a.available})

  def handle_event("reset", _, socket), do: draft(socket, LayoutOptions.default())

  def handle_event("save", _, %{assigns: a} = socket) do
    case save_layout(a) do
      {:ok, layout} ->
        notify_widgets(socket, layout)
        draft(assign(socket, :layout, layout), nil)

      {:error, {:layout_changed, latest}} ->
        notify_widgets(socket, latest)

        {:noreply,
         assign(socket,
           layout: latest,
           draft: visible_layout(latest, a.branch_id, a.available),
           error: gettext("Настройки изменились в другом окне. Загружена актуальная версия.")
         )}

      {:error, reason} ->
        {:noreply, assign(socket, :error, error(reason))}
    end
  end

  def handle_event("width", %{"item" => item}, %{assigns: %{draft: draft}} = socket) do
    if is_nil(socket.assigns.branch_id) and item in draft.widgets do
      draft(socket, Map.update!(draft, :compact_widgets, &change(&1, "toggle", item, %{})))
    else
      {:noreply, socket}
    end
  end

  def handle_event(event, %{"kind" => kind, "item" => item} = params, socket)
      when kind in ["widgets", "shortcuts"] and event in ["toggle", "drop"] do
    key = String.to_existing_atom(kind)

    if item in catalog(key, socket.assigns) do
      layout = Map.update!(socket.assigns.draft, key, &change(&1, event, item, params))
      draft(socket, layout)
    else
      {:noreply, socket}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp notify_widgets(socket, layout) do
    a = socket.assigns

    if a.branch_id && connected?(socket) do
      send(
        self(),
        {:overview_widgets, a.org_id, a.branch_id,
         visible_layout(layout, a.branch_id, a.available).widgets}
      )
    end
  end

  defp read_layout(%{branch_id: nil} = a), do: Ritmica.Reports.dashboard(a.actor, a.org_id)
  defp read_layout(a), do: Ritmica.Reports.branch_overview(a.actor, a.org_id, a.branch_id)

  defp save_layout(%{branch_id: nil} = a),
    do: Ritmica.Reports.save_dashboard(a.actor, a.org_id, a.layout, a.draft)

  defp save_layout(%{draft: %{widgets: []}}), do: {:error, :empty_widgets}

  defp save_layout(a) do
    # Keep choices for temporarily unavailable modules until they are enabled again.
    widgets = a.draft.widgets ++ (a.layout.widgets -- a.available)

    Ritmica.Reports.save_branch_overview(a.actor, a.org_id, a.branch_id, a.layout, %{
      widgets: widgets
    })
  end

  defp visible_layout(layout, nil, _available), do: layout

  defp visible_layout(%{widgets: widgets}, _, available) do
    case Enum.filter(widgets, &(&1 in available)) do
      [] -> %{widgets: available}
      visible -> %{widgets: visible}
    end
  end

  defp catalog(:widgets, a), do: a.available
  defp catalog(:shortcuts, %{branch_id: nil}), do: LayoutOptions.catalog(:shortcuts)
  defp catalog(:shortcuts, _), do: []

  defp title(nil), do: gettext("Настроить сводку")
  defp title(_), do: gettext("Настроить обзор")

  defp sections(nil),
    do: [{:widgets, gettext("Блоки сводки")}, {:shortcuts, gettext("Быстрые переходы")}]

  defp sections(_), do: [{:widgets, gettext("Блоки обзора")}]

  defp draft(socket, value), do: {:noreply, assign(socket, draft: value, error: nil)}

  defp change(selected, "toggle", item, _),
    do: if(item in selected, do: List.delete(selected, item), else: selected ++ [item])

  defp change(selected, "drop", item, %{"target" => target}) do
    with true <- item in selected,
         destination when is_integer(destination) <- Enum.find_index(selected, &(&1 == target)) do
      selected |> List.delete(item) |> List.insert_at(destination, item)
    else
      _ -> selected
    end
  end

  defp change(selected, _, _, _), do: selected

  defp label("visits"), do: gettext("Индивидуальные визиты")
  defp label("groups"), do: gettext("Групповые занятия")
  defp label("waitlist"), do: gettext("Лист ожидания")
  defp label("metrics"), do: gettext("Показатели дня")
  defp label("statuses"), do: gettext("Визиты по статусам")
  defp label("branches"), do: gettext("Локации")
  defp label("shortcuts"), do: gettext("Быстрые переходы")
  defp label("records"), do: gettext("Записи")
  defp label("customers"), do: gettext("Клиенты")
  defp label("team"), do: gettext("Команда")
  defp label("analytics"), do: gettext("Аналитика")

  defp error(:empty_widgets), do: gettext("Выберите хотя бы один блок.")

  defp error(:empty_shortcuts),
    do: gettext("Добавьте переход или скройте блок быстрых переходов.")

  defp error(_), do: gettext("Не удалось сохранить настройки.")
end

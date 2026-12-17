defmodule RitmicaWeb.ScheduleHistory do
  @moduledoc false
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.OperationsLive.AuditCatalog
  import RitmicaWeb.GroupsLive.Workspace, only: [local: 2]

  @impl true
  def update(assigns, socket) do
    {series, dates} =
      case assigns.details do
        %{session: session} ->
          {nil, %{session.id => session.starts_at}}

        %{series: series, dates: rows} ->
          {series.id, Map.new(rows, &{&1.session.id, &1.session.starts_at})}
      end

    {:ok,
     socket |> assign(assigns) |> assign(series: series, dates: dates, events: []) |> load(nil)}
  end

  @impl true
  def handle_event("more", _, socket) do
    {:noreply, load(socket, socket.assigns.next)}
  end

  defp load(socket, cursor) do
    %{actor: actor, data: data, series: series, dates: dates, events: events} = socket.assigns

    case Ritmica.Audit.schedule_history(actor, data.org.id, series, Map.keys(dates), cursor) do
      {:ok, page} -> assign(socket, events: events ++ page.rows, next: page.next, error: false)
      _ -> assign(socket, events: [], next: nil, error: true)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class="schedule-history" aria-label={gettext("История изменений")}>
      <p :if={@error} role="alert">{gettext("Не удалось загрузить историю.")}</p>
      <RitmicaWeb.History.events id={@id} rows={@events} zone={@data.branch.time_zone} title={&headline/1} empty={if !@error, do: gettext("Изменений пока нет.")}>
        <:detail :let={entry}>
          <span :if={@series && entry.subject_type == "class_session"}>{local(@dates[entry.subject], @data.branch)}</span>
          <% changes = if entry.operation == "update", do: AuditCatalog.transitions(entry, @data), else: [] %>
          <dl :if={changes != []}>
            <div :for={{label, before, value} <- changes}>
              <dt>{label}</dt><dd><span :if={before}>{before} → </span>{value}</dd>
            </div>
          </dl>
        </:detail>
        <:continuation>
          <SaladUI.Button.button :if={@next} variant="outline" class="work-button work-outline"
        type="button" phx-click="more" phx-target={@myself}>{gettext("Показать ещё")}</SaladUI.Button.button>
        </:continuation>
      </RitmicaWeb.History.events>
    </section>
    """
  end

  defp headline(%{action: "class_session.cancelled"}), do: gettext("Занятие отменено")

  defp headline(%{action: "class_session.attendance_closed"}),
    do: gettext("Посещаемость отмечена")

  defp headline(%{action: "class_series.sessions_added"}), do: gettext("Добавлены даты")
  defp headline(%{action: "class_series.trainer_replaced"}), do: gettext("Исполнитель заменён")

  defp headline(%{subject_type: "class_series", operation: "insert"}),
    do: gettext("Расписание создано")

  defp headline(%{subject_type: "class_series"}), do: gettext("Расписание изменено")
  defp headline(%{operation: "insert"}), do: gettext("Занятие создано")
  defp headline(%{operation: "delete"}), do: gettext("Занятие удалено")
  defp headline(_), do: gettext("Занятие изменено")
end

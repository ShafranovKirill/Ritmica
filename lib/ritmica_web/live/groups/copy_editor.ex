defmodule RitmicaWeb.GroupsLive.CopyEditor do
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.{AdminFields, GroupNavigation}
  import RitmicaWeb.GroupsLive.Workspace, only: [parse_day: 1]
  import RitmicaWeb.AdminFields, only: [id: 1]

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    {:ok,
     assign_new(socket, :draft, fn -> %{} end)
     |> assign_new(:dates, fn -> [] end)
     |> assign_new(:plan, fn -> nil end)
     |> assign_new(:review_entries, fn -> [] end)
     |> assign_new(:error, fn -> nil end)
     |> assign_new(:key, &Ecto.UUID.generate/0)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div>
    <AdminFields.create_dialog id="group-copy" title={gettext("Копирование расписания")}
      trigger={if @row, do: "copy-row-#{@row}", else: "copy-day-#{@day}"} close_path={GroupNavigation.path(@data.org.id, @data.branch.id, %{"day" => @data.day})}>
      <p>{gettext("Исходная дата — %{date}. Записи клиентов остаются в исходных занятиях.", date: Calendar.strftime(@day, "%d.%m.%Y"))}</p>
      <form id="group-copy-form" data-admin-editor data-editor-key={@key} data-editor-selection={Enum.join(@dates, ",")} class="admin-stack" phx-target={@myself} phx-submit="preview" phx-change="change">
        <AdminFields.field name="selection" type="select" id="group-copy-selection" label={gettext("Куда копировать")} value={@draft["selection"] || "range"} options={[{gettext("Диапазон и дни недели"), "range"}, {gettext("Отдельные даты"), "dates"}]} />
        <div :if={@draft["selection"] == "dates"} class="admin-stack">
          <AdminFields.field name="date" type="date" label={gettext("Добавить дату")} value={@draft["date"]} />
          <SaladUI.Button.button type="button" class="work-button work-outline" variant="outline" phx-click="add-date" phx-target={@myself}>{gettext("Добавить дату")}</SaladUI.Button.button>
          <div class="admin-actions"><SaladUI.Button.button :for={date <- @dates} type="button" variant="outline" class="work-button work-outline" phx-click="remove-date" phx-target={@myself} phx-value-date={date}>{Calendar.strftime(date, "%d.%m.%Y")} · {gettext("Убрать")}</SaladUI.Button.button></div>
        </div>
        <div :if={@draft["selection"] != "dates"} class="admin-stack">
        <AdminFields.interval start_name="first" end_name="last" start_label={gettext("С даты")} end_label={gettext("По дату")} start_value={@draft["first"]} end_value={@draft["last"]} />
        <fieldset><legend>{gettext("Дни недели")}</legend>
          <SaladUI.Label.label :for={{label, day} <- Enum.with_index(~w(Пн Вт Ср Чт Пт Сб Вс), 1)} class="service-toggle">
            <RitmicaWeb.WorkplaceControls.checkbox name="weekdays[]" value={to_string(day)}
              checked={to_string(day) in Map.get(@draft, "weekdays", [])} /> {label}
          </SaladUI.Label.label>
        </fieldset>
        </div>
        <RitmicaWeb.Disclosure.section :if={length(@data.spaces) > 1 && @review_entries != []} id="copy-space-review" open={true}>
          <:title>{gettext("Пространства по датам")}</:title>
          <div :for={entry <- @review_entries} class="admin-stack">
            <p>{RitmicaWeb.GroupsLive.Workspace.local(entry.item.session_start, @data.branch)}</p>
            <RitmicaWeb.SpaceField.field id={"copy-space-#{entry.item.copy_key}"}
              name={"spaces[#{entry.item.copy_key}][space_id]"}
              spaces={@data.spaces} service_id={hd(entry.item.service_ids)}
              value={get_in(@draft, ["spaces", entry.item.copy_key, "space_id"]) || entry.group_space || entry.item.space_id}
              error={if @plan, do: conflict_text(entry.conflict)} />
          </div>
        </RitmicaWeb.Disclosure.section>
        <SaladUI.Button.button variant="outline" class="work-button work-outline">{gettext("Проверить даты")}</SaladUI.Button.button>
      </form>
      <p :if={@error} role="alert">{@error}</p>
      <div :if={@plan} class="admin-stack" aria-live="polite">
        <p>{Enum.map_join(@plan.dates, ", ", &Calendar.strftime(&1, "%d.%m.%Y"))}</p>
        <p>{gettext("Занятий к созданию: %{count}. Конфликтов: %{conflicts}.", count: @plan.creations, conflicts: length(@plan.conflicts))}</p>
        <p>{gettext("Затронутых клиентских записей: %{count}", count: length(@plan.affected_bookings))}</p>
        <ul :if={@plan.conflicts != []}><li :for={conflict <- @plan.conflicts}>{RitmicaWeb.GroupsLive.Workspace.local(conflict.item.session_start, @data.branch)} · {conflict_text(conflict.conflict)}</li></ul>
        <SaladUI.Button.button :if={@plan.conflicts == []} class="work-button work-primary" phx-target={@myself} phx-click="confirm">{gettext("Создать копии")}</SaladUI.Button.button>
      </div>
    </AdminFields.create_dialog>
    </div>
    """
  end

  @impl true
  def handle_event("change", draft, socket),
    do: {:noreply, assign(socket, draft: draft, plan: nil, error: nil)}

  def handle_event("add-date", _, socket) do
    dates = socket.assigns.dates

    case parse_day(socket.assigns.draft["date"]) do
      %Date{} = day when length(dates) < 104 ->
        {:noreply,
         assign(socket, dates: Enum.sort(Enum.uniq([day | dates]), Date), plan: nil, error: nil)}

      _ ->
        {:noreply, assign(socket, error: gettext("Проверьте выбранную дату."))}
    end
  end

  def handle_event("remove-date", %{"date" => value}, socket),
    do:
      {:noreply,
       assign(socket, dates: List.delete(socket.assigns.dates, parse_day(value)), plan: nil)}

  def handle_event("preview", draft, socket), do: review(socket, draft, :preview)

  def handle_event("confirm", _, %{assigns: %{plan: plan, draft: draft}} = socket)
      when not is_nil(plan),
      do: review(socket, draft, :confirm)

  def handle_event("confirm", _, socket), do: {:noreply, socket}

  defp review(socket, draft, action) do
    %{data: %{org: org, branch: branch} = data, actor: actor, day: day, row: row} = socket.assigns

    result =
      with {:ok, range, weekdays} <- selection(draft, socket.assigns.dates),
           {:ok, sessions} <-
             Ritmica.Scheduling.journal_sessions(actor, org.id, branch.id, day, :day) do
        rows =
          for %{session: session} <- sessions,
              is_nil(session.cancelled_at),
              is_nil(row) or row == to_string(session.id),
              local = DateTime.shift_zone!(session.starts_at, branch.time_zone),
              DateTime.to_date(local) == day do
            %{
              time: DateTime.to_time(local),
              utc_offset: local.utc_offset + local.std_offset,
              performer_id: session.performer_id,
              service_id: session.service_id,
              capacity: session.capacity,
              duration: DateTime.diff(session.ends_at, session.starts_at, :second),
              source_session_id: session.id,
              space_ids_by_date: overrides(draft, session.id),
              space_id:
                RitmicaWeb.SpaceField.selected_id(
                  data.spaces,
                  session.service_id,
                  session.space_id
                )
            }
          end

        case action do
          :preview ->
            Ritmica.Scheduling.preview_group_copy(actor, org.id, branch.id, rows, range, weekdays)

          :confirm ->
            Ritmica.Scheduling.confirm_group_copy(
              actor,
              org.id,
              branch.id,
              rows,
              range,
              weekdays,
              socket.assigns.plan.revision,
              socket.assigns.key
            )
        end
      end

    case result do
      {:ok, plan} when action == :preview ->
        {:noreply,
         assign(socket, draft: draft, plan: plan, review_entries: plan.entries, error: nil)}

      {:ok, _ids} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Копии занятий созданы."))
         |> push_patch(to: GroupNavigation.path(org.id, branch.id, %{"day" => data.day}))}

      _ ->
        {:noreply,
         assign(socket,
           draft: draft,
           plan: nil,
           error:
             gettext("Проверьте исходные занятия, диапазон и дни недели. Повторите проверку дат.")
         )}
    end
  end

  defp overrides(%{"spaces" => values}, session_id)
       when is_map(values) and map_size(values) <= 104 do
    prefix = "#{session_id}-"

    for {key, %{"space_id" => value}} <- values, String.starts_with?(key, prefix), into: %{} do
      {String.replace_prefix(key, prefix, ""), id(value)}
    end
  end

  defp overrides(_, _), do: %{}

  defp conflict_text(nil), do: nil
  defp conflict_text({:space, reason}), do: reason
  defp conflict_text(_), do: gettext("Проверьте график и пересечения у сотрудника.")

  defp selection(%{"selection" => "dates"}, dates), do: {:ok, dates, []}

  defp selection(draft, _) do
    with %Date{} = first <- parse_day(draft["first"]),
         %Date{} = last <- parse_day(draft["last"]),
         true <- Date.compare(last, first) != :lt do
      weekdays = for n <- 1..7, to_string(n) in List.wrap(draft["weekdays"]), do: n
      {:ok, Date.range(first, last), weekdays}
    end
  end
end

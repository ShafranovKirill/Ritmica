defmodule RitmicaWeb.SidebarStaff do
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent
  alias Ritmica.{Scheduling, Workplace}
  alias Ritmica.Scheduling.{Calendar, Journal, OnlineHours}
  alias RitmicaWeb.StaffScheduleDialog

  @modes %{
    "edit" => :edit,
    "cancel" => :cancel,
    "add" => :add,
    "add_day" => :add_day,
    "remove" => :remove,
    "online" => :online
  }
  @empty_interval %{"from" => "", "to" => ""}

  @impl true
  def mount(socket), do: {:ok, assign(socket, person: nil, notice: nil, error: nil)}

  @impl true
  def update(assigns, socket) do
    people =
      case assigns.performers do
        nil ->
          case Journal.performers(assigns.actor, assigns.org, assigns.branch.id) do
            {:ok, list} -> list
            _ -> []
          end

        list ->
          list
      end

    socket =
      if socket.assigns.person &&
           (socket.assigns[:access] != assigns[:access] ||
              socket.assigns.branch.id != assigns.branch.id ||
              Enum.all?(people, &(&1.id != socket.assigns.person.id))) do
        assign(socket,
          person: nil,
          rules: [],
          shifts: [],
          breaks: [],
          working: [],
          slots: [],
          online: nil,
          initial_online: nil,
          range: nil,
          initial_range: nil,
          error: nil,
          notice: nil
        )
      else
        socket
      end

    {:ok, socket |> assign(assigns) |> assign(people: people)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id <> "-actions"}>
      <RitmicaWeb.WorkplaceControls.toast :if={@notice}>{@notice}</RitmicaWeb.WorkplaceControls.toast>
      <StaffScheduleDialog.dialog :if={@person} person={@person} mode={@mode} day={@selected_day}
        target={@myself} trigger={@trigger} month={@month} days={@selected}
        working={@working} shifts={@shifts} breaks={@breaks} slots={@slots} range={@range}
        occupied={@occupied} windows={@windows} branch={@branch} access={@access} online={@online} error={@error} />

    </div>
    """
  end

  defp icon(assigns) do
    ~H"""
    <svg class="work-nav-icon" width="18" height="18" fill="none" stroke="currentColor"
      stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <use href={"/work-assets/vendor/lucide.svg#" <> @name} />
    </svg>
    """
  end

  defp staff_path(journal, id, day, view) do
    uri = URI.parse(journal)

    params =
      URI.decode_query(uri.query || "")
      |> Map.delete("performer")
      |> Map.merge(%{"staff" => id, "day" => day, "view" => view})

    URI.to_string(%{uri | query: URI.encode_query(params)})
  end

  def journal_actions(assigns) do
    ~H"""
    <SaladUI.Menu.menu class="journal-action-menu journal-staff-actions" id={@id <> "-menu"} popover="auto"
      role="group" aria-label={gettext("График: ") <> @person.name}>
      <SaladUI.Menu.menu_group class="journal-action-group">
        <.action id={@id} person={@person} day={@day} target={@target} action="edit" label={gettext("Изменить рабочее время")} icon="clock" />
        <.action id={@id} person={@person} day={@day} target={@target} action="cancel" label={gettext("Отменить рабочий день")} icon="x" />
      </SaladUI.Menu.menu_group>
      <SaladUI.Menu.menu_separator class="journal-action-separator" />
      <SaladUI.Menu.menu_group class="journal-action-group">
        <.action id={@id} person={@person} day={@day} target={@target} action="add" label={gettext("Добавить рабочие дни")} icon="plus" />
        <.action id={@id} person={@person} day={@day} target={@target} action="remove" label={gettext("Убрать рабочие дни")} icon="minus" />
        <.link class="journal-action"
          navigate={"/admin/organizations/#{@org}/branches/#{@branch.id}/work-schedule?staff=#{@person.id}&date=#{@day}"}>
          <.icon name="calendar-days" /> <span>{gettext("Настроить график работы")}</span>
        </.link>
      </SaladUI.Menu.menu_group>
      <SaladUI.Menu.menu_separator class="journal-action-separator" />
      <.action id={@id} person={@person} day={@day} target={@target} action="online" label={gettext("Изменить время для онлайн-записи")} icon="clock" />
    </SaladUI.Menu.menu>
    """
  end

  attr(:icon, :string, default: nil)
  attr(:id, :string, required: true)
  attr(:person, :map, required: true)
  attr(:day, :any, required: true)
  attr(:target, :any, required: true)
  attr(:action, :string, required: true)
  attr(:label, :string, required: true)

  defp action(assigns) do
    ~H"""
    <SaladUI.Button.button type="button" variant="outline" class="journal-action"
      id={@id <> "-" <> @action} {%{popovertarget: @id <> "-menu", popovertargetaction: "hide"}}
      phx-click="open" phx-target={@target} phx-value-person={@person.id}
      phx-value-mode={@action} phx-value-day={@day} phx-value-trigger={@id}>
      <.icon :if={@icon} name={@icon} /> <span>{@label}</span>
    </SaladUI.Button.button>
    """
  end

  @impl true
  def handle_event(
        "open",
        %{"person" => id, "mode" => mode, "day" => date, "trigger" => trigger},
        socket
      ) do
    a = socket.assigns

    actor = a.actor

    with {:ok, %{account_id: ^actor}} <- Workplace.authenticate(a.work_token, "staff"),
         %{id: pid} = person <- Enum.find(a.people, &(to_string(&1.id) == id)),
         {:ok, mode} <- Map.fetch(@modes, mode),
         {:ok, day} <- parse_date(date),
         {:ok, rules} <- Scheduling.list_rules(a.actor, a.org, a.branch.id, pid) do
      effective = Calendar.effective_rules(rules, day)
      month = Date.beginning_of_month(day)
      shifts = intervals(effective, :shift)

      {:ok, {windows, occupied}} =
        Ritmica.Scheduling.Windows.schedule_impact(a.actor, a.org, a.branch.id, pid, [day])

      slots =
        if mode == :online,
          do: OnlineHours.working_minutes(a.branch, day, rules, windows),
          else: []

      configured = if mode == :online, do: OnlineHours.get(a.branch, pid, day)

      enabled =
        if configured, do: configured.minutes, else: 0..1439//a.branch.booking_step_minutes

      range =
        if configured,
          do: online_range(configured.from_minute, configured.to_minute),
          else: online_range(slots)

      online = MapSet.intersection(MapSet.new(slots), MapSet.new(enabled))

      {:noreply,
       assign(socket,
         windows: windows,
         occupied: occupied,
         person: person,
         mode: mode,
         selected_day: day,
         trigger:
           if(
             trigger in [
               "staff-more-#{pid}",
               "journal-staff-#{pid}-#{day}",
               "schedule-cell-#{pid}-#{day}"
             ],
             do: trigger
           ),
         rules: rules,
         month: month,
         working: working_days(a.branch, rules, month),
         selected: MapSet.new(),
         shifts:
           if(mode in [:add, :add_day] || shifts == [],
             do: [%{"from" => "09:00", "to" => "18:00"}],
             else: shifts
           ),
         breaks: if(mode in [:add, :add_day], do: [], else: intervals(effective, :break)),
         slots: slots,
         online: online,
         initial_online: online,
         range: range,
         initial_range: range,
         error: nil,
         notice: nil
       )}
    else
      _ -> {:noreply, assign(socket, notice: gettext("Не удалось открыть график сотрудника."))}
    end
  end

  def handle_event("close", _, socket), do: {:noreply, assign(socket, person: nil)}

  def handle_event("month", %{"by" => by}, %{assigns: %{mode: mode}} = socket)
      when by in ["-12", "-1", "1", "12"] and mode in [:add, :remove] do
    a = socket.assigns
    month = Date.shift(a.month, month: String.to_integer(by))

    if month.year in 1900..9998,
      do:
        {:noreply, assign(socket, month: month, working: working_days(a.branch, a.rules, month))},
      else: {:noreply, socket}
  end

  def handle_event("day", %{"date" => value}, %{assigns: %{mode: mode}} = socket)
      when mode in [:add, :remove] do
    a = socket.assigns

    with {:ok, day} <- parse_date(value),
         true <- Date.beginning_of_month(day) == a.month,
         true <- MapSet.member?(a.working, day) == (mode == :remove) do
      selected = toggle(a.selected, day)

      if MapSet.size(selected) <= 62,
        do:
          (case Ritmica.Scheduling.Windows.schedule_impact(
                  a.actor,
                  a.org,
                  a.branch.id,
                  a.person.id,
                  selected
                ) do
             {:ok, {windows, occupied}} ->
               {:noreply,
                assign(socket,
                  selected: selected,
                  windows: windows,
                  occupied: occupied,
                  error: nil
                )}

             _ ->
               {:noreply, assign(socket, error: gettext("Нет доступа к графику"))}
           end),
        else: {:noreply, assign(socket, error: gettext("Выберите до 62 дней за один раз."))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("change", params, socket), do: {:noreply, update_form(socket, params)}

  def handle_event("add_interval", %{"field" => field}, socket)
      when field in ["shifts", "breaks"] do
    key = if field == "shifts", do: :shifts, else: :breaks
    rows = socket.assigns[key] || []

    {:noreply,
     socket |> assign(key, Enum.take(rows ++ [@empty_interval], 12)) |> assign(error: nil)}
  end

  def handle_event("remove_interval", %{"field" => field, "index" => index}, socket)
      when field in ["shifts", "breaks"] do
    key = if field == "shifts", do: :shifts, else: :breaks

    case Integer.parse(index) do
      {i, ""} when i >= 0 ->
        rows = List.delete_at(socket.assigns[key] || [], i)

        {:noreply,
         socket
         |> assign(key, if(key == :shifts && rows == [], do: [@empty_interval], else: rows))
         |> assign(error: nil)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("slot", %{"minute" => value}, %{assigns: %{mode: :online}} = socket) do
    case Integer.parse(value) do
      {minute, ""} ->
        a = socket.assigns
        minutes = StaffScheduleDialog.limit_online(toggle(a.online, minute), a.slots, a.range)
        {:noreply, assign(socket, online: minutes, error: nil)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("slot_group", %{"key" => key}, %{assigns: %{mode: :online}} = socket) do
    a = socket.assigns

    case List.keyfind(StaffScheduleDialog.slot_groups(a.slots, a.range), key, 0) do
      {_, _, minutes} ->
        group = MapSet.new(minutes)

        online =
          if MapSet.subset?(group, a.online),
            do: MapSet.difference(a.online, group),
            else: MapSet.union(a.online, group)

        {:noreply, assign(socket, online: online, error: nil)}

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("reset", _, %{assigns: %{mode: :online}} = socket) do
    {:noreply,
     assign(socket,
       online: socket.assigns.initial_online,
       range: socket.assigns.initial_range,
       error: nil
     )}
  end

  def handle_event("save", params, %{assigns: %{person: %{id: pid}}} = socket) do
    socket = update_form(socket, params)
    a = socket.assigns
    actor = a.actor

    with {:ok, %{account_id: ^actor}} <- Workplace.authenticate(a.work_token, "staff"),
         {:ok, day} <- save(a, pid) do
      if a[:on_saved] do
        send(self(), a.on_saved)
        {:noreply, assign(socket, person: nil, notice: gettext("Сохранено."))}
      else
        {:noreply, push_navigate(socket, to: staff_path(a.journal, pid, day, "week"))}
      end
    else
      {:error, :workday_conflict} ->
        {:noreply,
         assign(socket,
           error:
             gettext(
               "График изменился или на это время есть записи. Проверьте расписание и перенесите записи."
             )
         )}

      {:error, {:overlapping_shift, index}} ->
        {:noreply, assign(socket, error: {:overlapping_shift, index})}

      {:error, :invalid_workdays} ->
        {:noreply,
         assign(socket, error: gettext("Проверьте даты, рабочие часы и время перерывов."))}

      _ ->
        {:noreply,
         assign(socket, error: gettext("Не удалось сохранить. Проверьте права доступа."))}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp save(%{mode: :online} = a, pid) do
    with {:ok, range} <- StaffScheduleDialog.range_bounds(a.range),
         {:ok, _} <-
           Scheduling.set_online_hours(
             a.actor,
             a.org,
             a.branch.id,
             pid,
             a.selected_day,
             MapSet.to_list(a.online),
             range
           ),
         do: {:ok, a.selected_day}
  end

  defp save(a, pid) do
    days =
      if a.mode in [:edit, :add_day, :cancel],
        do: [a.selected_day],
        else: MapSet.to_list(a.selected)

    operation = Map.get(%{cancel: :remove, add_day: :add}, a.mode, a.mode)

    with {:ok, shifts} <- parse_intervals(if(operation == :remove, do: [], else: a.shifts)),
         {:ok, breaks} <- parse_intervals(if(operation == :remove, do: [], else: a.breaks)),
         {:ok, _} <-
           Scheduling.change_workdays(
             a.actor,
             a.org,
             a.branch.id,
             pid,
             operation,
             days,
             shifts,
             breaks
           ),
         do: {:ok, Enum.min(days, Date)}
  end

  defp update_form(%{assigns: %{mode: mode}} = socket, params)
       when mode in [:edit, :add, :add_day] do
    assign(socket,
      shifts: form_intervals(params["shifts"]),
      breaks: form_intervals(params["breaks"]),
      error: nil
    )
  end

  defp update_form(%{assigns: %{mode: :online}} = socket, %{"range" => range})
       when is_map(range) do
    a = socket.assigns

    online =
      if StaffScheduleDialog.valid_range?(range),
        do: StaffScheduleDialog.limit_online(a.online, a.slots, range),
        else: a.online

    assign(socket, range: range, online: online, error: nil)
  end

  defp update_form(socket, _), do: socket

  defp toggle(set, value) do
    if MapSet.member?(set, value), do: MapSet.delete(set, value), else: MapSet.put(set, value)
  end

  defp form_intervals(params) when is_map(params) do
    params
    |> Enum.sort_by(fn {index, _} -> String.pad_leading(index, 2, "0") end)
    |> Enum.take(12)
    |> Enum.map(fn
      {_, %{"from" => from, "to" => to}} when is_binary(from) and is_binary(to) ->
        %{"from" => from, "to" => to}

      _ ->
        @empty_interval
    end)
  end

  defp form_intervals(_), do: []

  defp parse_date(date) do
    case Date.from_iso8601(date) do
      {:ok, %{year: year} = day} when year in 1900..9998 -> {:ok, day}
      _ -> {:error, :invalid_workdays}
    end
  end

  defp parse_intervals(rows) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, acc} ->
      with %{"from" => start, "to" => finish} when is_binary(start) and is_binary(finish) <- row,
           {:ok, from} <- Time.from_iso8601(start <> ":00"),
           {:ok, to} <- Time.from_iso8601(finish <> ":00") do
        {:cont, {:ok, [{from, to} | acc]}}
      else
        _ -> {:halt, {:error, :invalid_workdays}}
      end
    end)
  end

  defp intervals(rules, kind) do
    for %{kind: ^kind, starts_at: from, ends_at: to} <- rules,
        do: %{
          "from" => Elixir.Calendar.strftime(from, "%H:%M"),
          "to" => Elixir.Calendar.strftime(to, "%H:%M")
        }
  end

  defp online_range([]), do: @empty_interval

  defp online_range(slots) do
    last = List.last(slots)
    finish = last + (5 - rem(last, 5))

    online_range(hd(slots), finish)
  end

  defp online_range(from, to) do
    %{
      "from" => StaffScheduleDialog.minute_label(from),
      "to" => if(to < 1440, do: StaffScheduleDialog.minute_label(to), else: "")
    }
  end

  defp working_days(branch, rules, month) do
    for date <- Date.range(month, Date.end_of_month(month)),
        Calendar.working(branch, date, rules) != [],
        into: MapSet.new(),
        do: date
  end
end

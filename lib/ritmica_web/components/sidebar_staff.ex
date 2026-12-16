defmodule RitmicaWeb.SidebarStaff do
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent
  alias Ritmica.{Scheduling, Workplace}
  alias Ritmica.Scheduling.{Calendar, Journal, OnlineHours, WorkdayTemplate}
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
  def mount(socket) do
    {:ok,
     assign(socket,
       person: nil,
       notice: nil,
       error: nil,
       plan: nil,
       plan_rules: %{},
       shift_delete_state: nil
     )}
  end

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
              Enum.all?(people, &(&1.id != socket.assigns.person.id)) ||
              Enum.any?(Map.keys(socket.assigns.plan_rules), fn id ->
                Enum.all?(people, &(&1.id != id))
              end)) do
        assign(socket,
          person: nil,
          plan: nil,
          plan_rules: %{},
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
        occupied={@occupied} windows={@windows} branch={@branch} access={@access} online={@online}
        error={@error} plan={@plan} preview={if @plan, do: plan_preview(assigns)}
        plan_people={if @plan, do: plan_people(assigns), else: []}
        plan_available_people={if @plan, do: @people, else: []}
        can_delete_shift={deletable_shift?(assigns)} confirming_shift_delete={@shift_delete_state == :confirming}
        restore_delete_focus={@shift_delete_state == :returned}
        min_date={if @plan, do: local_today(@branch)} />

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
        <SaladUI.Button.button :if={@closure_path} type="button" variant="outline" class="journal-action"
          id={@id <> "-closure"} {%{popovertarget: @id <> "-menu", popovertargetaction: "hide"}}
          phx-click={Phoenix.LiveView.JS.patch(@closure_path)}>
          <.icon name="minus" /> <span>{gettext("Техническое закрытие")}</span>
        </SaladUI.Button.button>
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
         {:ok, day} <- editor_date(a, mode, day),
         {:ok, rules} <- Scheduling.list_rules(a.actor, a.org, a.branch.id, pid) do
      effective = Calendar.effective_rules(rules, day)
      month = Date.beginning_of_month(day)
      shifts = intervals(effective, :shift)

      plan =
        if plan_editor?(a) && mode in [:edit, :add_day, :add, :remove, :cancel] do
          plan_options(WorkdayTemplate.defaults(), mode)
        end

      selected = if plan && mode not in [:add, :remove], do: MapSet.new([day]), else: MapSet.new()
      impact_days = if plan, do: selected, else: [day]

      breaks =
        cond do
          mode in [:add, :add_day] -> []
          plan -> effective |> Enum.reject(& &1.class_series_id) |> intervals(:break)
          true -> intervals(effective, :break)
        end

      {:ok, {windows, occupied}} =
        Ritmica.Scheduling.Windows.schedule_impact(a.actor, a.org, a.branch.id, pid, impact_days)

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
         plan: plan,
         shift_delete_state: nil,
         plan_rules: if(plan, do: %{pid => rules}, else: %{}),
         plan_excluded: MapSet.new(),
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
         selected: selected,
         shifts:
           if(mode in [:add, :add_day] || shifts == [],
             do: [%{"from" => "09:00", "to" => "18:00"}],
             else: shifts
           ),
         breaks: breaks,
         slots: slots,
         online: online,
         initial_online: online,
         range: range,
         initial_range: range,
         error: nil,
         notice: nil
       )}
    else
      {:error, :past_workday} ->
        {:noreply,
         assign(socket, notice: gettext("Прошедшие даты доступны только для просмотра."))}

      _ ->
        {:noreply, assign(socket, notice: gettext("Не удалось открыть график сотрудника."))}
    end
  end

  def handle_event("close", _, socket) do
    {:noreply, assign(socket, person: nil, plan: nil, plan_rules: %{}, shift_delete_state: nil)}
  end

  def handle_event("delete_shift_prompt", _, socket) do
    if deletable_shift?(socket.assigns) do
      {:noreply, assign(socket, shift_delete_state: :confirming, error: nil)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("delete_shift_back", _, socket) do
    {:noreply, assign(socket, shift_delete_state: :returned, error: nil)}
  end

  def handle_event("delete_shift", _, %{assigns: %{shift_delete_state: :confirming}} = socket) do
    a = socket.assigns
    actor = a.actor
    day = a.selected_day

    result =
      with true <- deletable_shift?(a),
           {:ok, %{account_id: ^actor}} <- Workplace.authenticate(a.work_token, "staff"),
           {:ok, _} <-
             Scheduling.apply_workday_plan(
               actor,
               a.org,
               a.branch.id,
               a.person.id,
               [{day, :closed}],
               [],
               [],
               expected_rules: a.rules,
               replace: true
             ) do
        {:ok, day}
      end

    save_result(socket, result, gettext("Смена удалена."))
  end

  def handle_event("plan_person", %{"id" => id}, %{assigns: %{plan: plan}} = socket)
      when is_map(plan) do
    a = socket.assigns

    with %{id: pid} <- Enum.find(a.people, &(to_string(&1.id) == id)),
         {:ok, rules} <- toggle_plan_person(a, pid) do
      {:noreply,
       socket
       |> assign(
         plan_rules: rules,
         plan: Map.put(plan, "replace", "false"),
         working: plan_working_days(a.branch, rules, a.month),
         error: nil
       )
       |> refresh_plan_impact(nil)}
    else
      _ -> {:noreply, assign(socket, error: gettext("Нет доступа к графику"))}
    end
  end

  def handle_event("month", %{"by" => by}, %{assigns: %{mode: mode, plan: nil}} = socket)
      when by in ["-12", "-1", "1", "12"] and mode in [:add, :remove] do
    change_month(socket, by)
  end

  def handle_event(
        "plan_calendar_month",
        %{"date" => value},
        %{assigns: %{plan: %{"pattern" => "manual"}, person: person}} = socket
      )
      when not is_nil(person) do
    a = socket.assigns

    with {:ok, day} <- parse_date(value),
         month = Date.beginning_of_month(day),
         false <- Date.before?(month, Date.beginning_of_month(local_today(a.branch))) do
      {:noreply,
       assign(socket, month: month, working: plan_working_days(a.branch, a.plan_rules, month))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event(
        "plan_calendar_dates",
        %{"dates" => values},
        %{assigns: %{plan: %{"pattern" => "manual"}, person: person}} = socket
      )
      when not is_nil(person) and is_binary(values) do
    a = socket.assigns

    with {:ok, dates} <- parse_calendar_dates(values),
         true <- valid_calendar_dates?(dates, a) do
      {:noreply, set_plan_dates(socket, :selected, dates)}
    else
      {:error, :too_many_dates} ->
        {:noreply, assign(socket, error: gettext("Выберите до 62 дней за один раз."))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(
        "plan_day",
        %{"date" => value},
        %{assigns: %{plan: plan, person: person}} = socket
      )
      when is_map(plan) and not is_nil(person) do
    a = socket.assigns

    with {:ok, day} <- parse_date(value),
         {:ok, dates} <- template_dates(a),
         true <- Enum.any?(dates, &match?({^day, _}, &1)),
         true <-
           not Date.before?(day, local_today(a.branch)) or MapSet.member?(plan_date_set(a), day) do
      {:noreply, toggle_plan_date(socket, day)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("day", %{"date" => value}, %{assigns: %{mode: mode, plan: nil}} = socket)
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

  def handle_event(
        "save",
        params,
        %{assigns: %{person: %{id: pid}, shift_delete_state: state}} = socket
      )
      when state != :confirming do
    socket = update_form(socket, params)
    a = socket.assigns
    actor = a.actor

    result =
      with {:ok, %{account_id: ^actor}} <- Workplace.authenticate(a.work_token, "staff") do
        save(a, pid)
      end

    save_result(socket, result, gettext("Сохранено."))
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp save_result(socket, {:ok, day}, notice) do
    a = socket.assigns

    if a[:on_saved] do
      send(self(), a.on_saved)

      {:noreply,
       assign(socket,
         person: nil,
         plan: nil,
         plan_rules: %{},
         shift_delete_state: nil,
         notice: notice
       )}
    else
      {:noreply, push_navigate(socket, to: staff_path(a.journal, a.person.id, day, "week"))}
    end
  end

  defp save_result(socket, result, _) do
    case result do
      {:error, {:performer_plan, performer, day, reason}} ->
        {:noreply,
         assign(socket, error: plan_person_error(socket.assigns.people, performer, day, reason))}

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

      {:error, :workday_replace_required} ->
        {:noreply,
         assign(socket,
           error: gettext("Подтвердите замену существующего графика или исключите занятые даты.")
         )}

      {:error, :past_workday} ->
        {:noreply,
         assign(socket, error: gettext("Прошедшие даты доступны только для просмотра."))}

      {:error, :invalid_workdays} ->
        {:noreply,
         assign(socket, error: gettext("Проверьте даты, рабочие часы и время перерывов."))}

      _ ->
        {:noreply,
         assign(socket, error: gettext("Не удалось сохранить. Проверьте права доступа."))}
    end
  end

  defp save(%{plan: plan} = a, _pid) when is_map(plan) do
    with {:ok, dates} <- template_dates(a),
         [{first, _} | _] = changes <- included_dates(dates, a),
         {:ok, shifts, breaks} <- plan_intervals(a, changes),
         {:ok, _} <- apply_plan(a, changes, shifts, breaks) do
      {:ok, first}
    else
      [] -> {:error, :invalid_workdays}
      error -> error
    end
  end

  defp save(%{mode: :online} = a, pid) do
    with {:ok, _day} <- editor_date(a, :online, a.selected_day),
         {:ok, range} <- StaffScheduleDialog.range_bounds(a.range),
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

  defp apply_plan(a, changes, shifts, breaks) do
    replace? = a.plan["replace"] == "true" || single_day_edit?(a, changes)
    original = a.person.id

    case Map.to_list(a.plan_rules) do
      [] ->
        {:error, :invalid_workdays}

      [{^original, expected_rules}] ->
        Scheduling.apply_workday_plan(
          a.actor,
          a.org,
          a.branch.id,
          original,
          changes,
          shifts,
          breaks,
          expected_rules: expected_rules,
          replace: replace?
        )

      _ ->
        Scheduling.apply_workday_plans(
          a.actor,
          a.org,
          a.branch.id,
          a.plan_rules,
          changes,
          shifts,
          breaks,
          replace: replace?
        )
    end
  end

  defp plan_person_error(people, performer, day, reason) do
    person = Enum.find(people, &(&1.id == performer))
    name = if person, do: person.name, else: gettext("Сотрудник")

    case {reason, day} do
      {:workday_conflict, %Date{}} ->
        gettext("%{name}, %{day} — график изменился или выбранное время занято.",
          name: name,
          day: Elixir.Calendar.strftime(day, "%d.%m.%Y")
        )

      {:workday_replace_required, %Date{}} ->
        gettext("%{name}, %{day} — подтвердите замену существующего графика.",
          name: name,
          day: Elixir.Calendar.strftime(day, "%d.%m.%Y")
        )

      {:past_workday, %Date{}} ->
        gettext("Прошедшие даты доступны только для просмотра.")

      _ ->
        gettext("%{name} — не удалось сохранить график. Проверьте права доступа.", name: name)
    end
  end

  defp update_form(%{assigns: %{plan: plan}} = socket, params) when is_map(plan) do
    previous_dates = plan_date_set(socket.assigns)
    changes = if is_map(params["plan"]), do: Map.take(params["plan"], Map.keys(plan)), else: %{}
    next = plan |> Map.merge(changes) |> plan_options(socket.assigns.mode)

    plan =
      if Map.delete(plan, "replace") != Map.delete(next, "replace"),
        do: Map.put(next, "replace", "false"),
        else: next

    socket = assign(socket, plan: plan, error: nil)

    socket =
      if is_map(params["shifts"]),
        do:
          assign(socket,
            shifts: form_intervals(params["shifts"]),
            breaks: form_intervals(params["breaks"])
          ),
        else: socket

    refresh_plan_impact(socket, previous_dates)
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

  defp change_month(socket, by) do
    a = socket.assigns
    month = Date.shift(a.month, month: String.to_integer(by))

    if month.year in 1900..9998 do
      {:noreply, assign(socket, month: month, working: working_days(a.branch, a.rules, month))}
    else
      {:noreply, socket}
    end
  end

  defp toggle_plan_person(a, performer) do
    if Map.has_key?(a.plan_rules, performer) do
      {:ok, Map.delete(a.plan_rules, performer)}
    else
      with {:ok, rules} <- Scheduling.list_rules(a.actor, a.org, a.branch.id, performer) do
        expected = if performer == a.person.id, do: a.rules, else: rules
        {:ok, Map.put(a.plan_rules, performer, expected)}
      end
    end
  end

  defp plan_people(a), do: Enum.filter(a.people, &Map.has_key?(a.plan_rules, &1.id))

  defp plan_working_days(branch, rules, month) do
    Enum.reduce(rules, MapSet.new(), fn {_performer, rules}, acc ->
      MapSet.union(acc, working_days(branch, rules, month))
    end)
  end

  defp parse_calendar_dates(values) when byte_size(values) <= 62 * 11 do
    dates = String.split(values)

    if length(dates) <= 62 do
      Enum.reduce_while(dates, {:ok, MapSet.new()}, fn value, {:ok, acc} ->
        case parse_date(value) do
          {:ok, date} -> {:cont, {:ok, MapSet.put(acc, date)}}
          error -> {:halt, error}
        end
      end)
    else
      {:error, :too_many_dates}
    end
  end

  defp parse_calendar_dates(_), do: {:error, :too_many_dates}

  defp valid_calendar_dates?(dates, a) do
    today = local_today(a.branch)

    dates
    |> MapSet.difference(a.selected)
    |> Enum.all?(fn date ->
      not Date.before?(date, today) and
        (a.mode != :remove ||
           Enum.any?(a.plan_rules, fn {_performer, rules} ->
             Calendar.working(a.branch, date, rules) != []
           end))
    end)
  end

  defp toggle_plan_date(socket, date) do
    a = socket.assigns
    key = if a.plan["pattern"] == "manual", do: :selected, else: :plan_excluded
    set_plan_dates(socket, key, toggle(a[key], date))
  end

  defp set_plan_dates(socket, key, selected) do
    a = socket.assigns

    cond do
      MapSet.equal?(a[key], selected) ->
        socket

      MapSet.size(selected) <= 62 ->
        socket
        |> assign(key, selected)
        |> assign(error: nil, plan: Map.put(a.plan, "replace", "false"))
        |> refresh_plan_impact(plan_date_set(a))

      true ->
        assign(socket, error: gettext("Выберите до 62 дней за один раз."))
    end
  end

  defp refresh_plan_impact(socket, previous_dates) do
    a = socket.assigns
    dates = plan_date_set(a)

    if dates != previous_dates do
      case plan_impact(a, dates) do
        {:ok, {windows, occupied}} ->
          assign(socket, windows: windows, occupied: occupied)

        _ ->
          assign(socket, windows: [], occupied: [], error: gettext("Нет доступа к графику"))
      end
    else
      socket
    end
  end

  defp plan_impact(a, dates) do
    people = plan_people(a)

    Enum.reduce_while(people, {:ok, {[], []}}, fn person, {:ok, {windows, occupied}} ->
      case Ritmica.Scheduling.Windows.schedule_impact(
             a.actor,
             a.org,
             a.branch.id,
             person.id,
             dates
           ) do
        {:ok, {person_windows, person_occupied}} ->
          name = if length(people) > 1, do: person.name

          {:cont,
           {:ok,
            {windows ++ Enum.map(person_windows, &Map.put(&1, :person_name, name)),
             occupied ++ Enum.map(person_occupied, &Map.put(&1, :person_name, name))}}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp plan_date_set(assigns) do
    case template_dates(assigns) do
      {:ok, dates} -> MapSet.new(included_dates(dates, assigns), &elem(&1, 0))
      _ -> MapSet.new()
    end
  end

  defp template_dates(assigns) do
    WorkdayTemplate.dates(assigns.plan, assigns.selected_day, assigns.selected)
  end

  defp plan_editor?(assigns),
    do: assigns[:on_saved] == :workday_saved && assigns.access.mode == :pro

  defp deletable_shift?(
         %{mode: :edit, plan: %{"pattern" => "manual"}, person: %{id: person}, selected_day: day} =
           a
       ) do
    a.selected == MapSet.new([day]) and Map.keys(a.plan_rules) == [person] and
      not Date.before?(day, local_today(a.branch)) and
      Calendar.working(a.branch, day, a.rules) != []
  end

  defp deletable_shift?(_), do: false

  defp editor_date(assigns, mode, day) do
    today = local_today(assigns.branch)

    cond do
      not plan_editor?(assigns) -> {:ok, day}
      mode in [:add, :remove] and Date.before?(day, today) -> {:ok, today}
      Date.before?(day, today) -> {:error, :past_workday}
      true -> {:ok, day}
    end
  end

  defp local_today(branch), do: Calendar.local_date(DateTime.utc_now(), branch)

  defp plan_options(plan, mode) when mode in [:remove, :cancel],
    do: %{plan | "pattern" => "manual", "status" => "closed"}

  defp plan_options(plan, _), do: plan

  defp included_dates(dates, %{plan: %{"pattern" => "manual"}}), do: dates

  defp included_dates(dates, assigns),
    do: Enum.reject(dates, &MapSet.member?(assigns.plan_excluded, elem(&1, 0)))

  defp single_day_edit?(%{mode: :edit, selected_day: day, person: %{id: pid}} = a, [{day, _}]),
    do: Map.keys(a.plan_rules) == [pid]

  defp single_day_edit?(_, _), do: false

  defp plan_intervals(assigns, changes) do
    if Enum.any?(changes, &match?({_, :working}, &1)) do
      with {:ok, shifts} <- parse_intervals(assigns.shifts),
           {:ok, breaks} <- parse_intervals(assigns.breaks),
           do: {:ok, shifts, breaks}
    else
      {:ok, [], []}
    end
  end

  defp plan_preview(assigns) do
    case template_dates(assigns) do
      {:ok, dates} ->
        included = included_dates(dates, assigns)
        today = local_today(assigns.branch)

        %{
          valid?: true,
          past?: Enum.any?(included, &Date.before?(elem(&1, 0), today)),
          selected: MapSet.new(included, &elem(&1, 0)),
          working?: Enum.any?(included, &match?({_, :working}, &1)),
          replace?:
            not single_day_edit?(assigns, included) and
              Enum.any?(assigns.plan_rules, fn {_performer, rules} ->
                Enum.any?(included, fn {date, _} ->
                  Scheduling.planned_workday?(assigns.branch, rules, date)
                end)
              end),
          dates: dates
        }

      _ ->
        %{
          valid?: false,
          past?: false,
          selected: MapSet.new(),
          working?: false,
          replace?: false,
          dates: []
        }
    end
  end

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

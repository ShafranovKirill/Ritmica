defmodule RitmicaWeb.WorkScheduleLive do
  @moduledoc false
  import RitmicaWeb.WorkScheduleLive.ScheduleData
  import RitmicaWeb.WorkScheduleLive.SchedulePaths
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  alias Ritmica.Permissions

  alias RitmicaWeb.{AdminFields, JournalPaths, ScheduleDrawer, WorkScheduleActivities}
  import WorkScheduleActivities, only: [interval_label: 2]

  defp localized_weekdays(),
    do: [
      gettext("Пн"),
      gettext("Вт"),
      gettext("Ср"),
      gettext("Чт"),
      gettext("Пт"),
      gettext("Сб"),
      gettext("Вс")
    ]

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     assign(socket,
       data: nil,
       error: nil,
       params: %{},
       staff_search: search_value(params["search"]),
       notice: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket =
      if params["mode"] != "actual" or params["entry"],
        do: assign(socket, notice: nil),
        else: socket

    {:noreply, socket |> assign(params: params) |> refresh()}
  end

  @impl true
  def handle_info(event, socket)
      when event in [
             :workplace_access_changed,
             :workday_saved,
             :visit_changed,
             :schedule_record_changed
           ],
      do: {:noreply, refresh(socket)}

  def handle_info({:visit_comment_undo_expired, id, token}, socket) do
    if AdminFields.id(socket.assigns.params["record"]) == id do
      send_update(RitmicaWeb.VisitComment, id: "comment-editor-#{id}", expire_undo: token)
    end

    {:noreply, socket}
  end

  def handle_info({:journal_saved, id}, %{assigns: %{data: data, params: params}} = socket)
      when not is_nil(data) do
    base = path(data, data.query)

    to = RitmicaWeb.DrawerPaths.after_save(base, id, params)

    {:noreply, push_patch(socket, to: to, replace: true)}
  end

  def handle_info({:journal_editor_closed, _}, %{assigns: %{data: data, params: params}} = socket)
      when not is_nil(data),
      do:
        {:noreply,
         push_patch(socket,
           to: RitmicaWeb.DrawerPaths.visit_return(path(data, data.query), params),
           replace: true
         )}

  def handle_info({:work_schedule_entry_saved, booked?}, %{assigns: %{data: data}} = socket) do
    notice =
      if booked?, do: gettext("Клиент записан."), else: gettext("Занятие создано без клиента.")

    {:noreply,
     socket |> assign(notice: notice) |> push_patch(to: path(data, data.query), replace: true)}
  end

  @impl true
  def handle_event("schedule_mode", %{"mode" => mode}, socket) do
    case socket.assigns.data do
      %{pro?: true} = data when mode in ["plan", "actual"] ->
        params = Map.merge(Map.take(socket.assigns.params, ~w(org branch)), data.query)

        params =
          if mode == "actual", do: Map.put(params, "mode", mode), else: Map.delete(params, "mode")

        {:noreply, socket |> assign(params: params, notice: nil) |> refresh()}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("filter", params, socket) do
    cond do
      is_nil(socket.assigns.data) ->
        {:noreply, socket}

      true ->
        data = socket.assigns.data
        {socket, params} = schedule_filter_input(socket, data, params)

        params =
          if data.mode == :actual,
            do: Map.replace(params, "sort", filters(params).sort),
            else: Map.delete(params, "sort")

        values =
          data.query
          |> Map.drop(~w(staff position specialization search space))
          |> Map.merge(filter_query(params))

        {:noreply, filter_patch(socket, data, values)}
    end
  end

  def handle_event("reset_schedule_filters", _, %{assigns: %{data: data}} = socket) do
    if data && data.pro? do
      {:noreply,
       socket
       |> assign(staff_search: "")
       |> filter_patch(
         data,
         Map.drop(data.query, Enum.map(visible_filter_keys(data), &to_string/1))
       )}
    else
      {:noreply, refresh(socket)}
    end
  end

  defp schedule_filter_input(socket, data, params) do
    if data.pro? do
      # Search can contain personnel contact details. Keep it out of navigation URLs.
      {assign(socket, staff_search: search_value(params["search"])),
       Map.drop(params, exclusions())}
    else
      {socket, params}
    end
  end

  defp filter_patch(socket, data, values) do
    to = path(data, values)

    legacy_filter? =
      data.pro? &&
        Enum.any?(exclusions(), &Map.has_key?(socket.assigns.params, &1))

    if to == path(data, data.query) and not legacy_filter?,
      do: refresh(socket),
      else: push_patch(socket, to: to, replace: true)
  end

  defp refresh(socket) do
    case load(socket.assigns.actor, socket.assigns.params, socket.assigns.staff_search) do
      {:ok, data} ->
        assign(socket, data: data, error: nil)

      {:error, :staff_profile_required} ->
        assign(socket,
          data: nil,
          error:
            gettext(
              "Для работы нужна активная карточка сотрудника в доступной вам локации. Обратитесь к владельцу компании."
            )
        )

      {:error, _} ->
        assign(socket, data: nil, error: gettext("График недоступен."))
    end
  end

  defp weekday(date), do: Enum.at(localized_weekdays(), Date.day_of_week(date) - 1)

  defp human_minutes(minutes) when rem(minutes, 60) == 0,
    do: gettext("%{hours} ч.", hours: div(minutes, 60))

  defp human_minutes(minutes),
    do:
      gettext("%{hours} ч. %{minutes} мин.",
        hours: div(minutes, 60),
        minutes: rem(minutes, 60)
      )

  defp period_total(%{mode: :actual} = data, person, period) do
    facts = Enum.map(period.days, &data.cells[{person.id, &1}].actual)
    count = facts |> Enum.flat_map(& &1.booked) |> Enum.uniq_by(& &1.id) |> length()
    {count, Enum.sum(Enum.map(facts, & &1.occupied_minutes))}
  end

  defp period_total(data, person, period) do
    cells = Enum.map(period.days, &data.cells[{person.id, &1}])
    {Enum.count(cells, &(&1.minutes > 0)), Enum.sum(Enum.map(cells, & &1.minutes))}
  end

  defp workers_on(data, day),
    do: Enum.count(data.performers, &(data.cells[{&1.id, day}].minutes > 0))

  defp booking_path(data, person, day, start \\ nil) do
    datetime =
      if is_integer(start) do
        start
        |> DateTime.from_unix!(:microsecond)
        |> RitmicaWeb.JournalEntryFields.local_input(data.branch)
      end

    JournalPaths.journal_path(data.org.id, data.branch.id, %{
      "day" => day,
      "view" => "day",
      "staff" => to_string(person.id),
      "new" => "1",
      "starts" => datetime,
      "staff_id" => to_string(person.id)
    })
  end

  defp entry_path(data, person, day, start \\ nil) do
    path(
      data,
      Map.merge(data.query, %{"entry" => person.id, "entry_day" => day, "start" => start})
    )
  end

  defp entry_trigger(person, day, nil), do: "schedule-book-#{person.id}-#{day}"
  defp entry_trigger(person, day, start), do: "schedule-book-#{person.id}-#{day}-#{start}"

  defp schedule_entry(data, %{"entry" => staff, "entry_day" => raw_day} = params)
       when data.can_create_entry? do
    id = AdminFields.id(staff)

    with {:ok, day} <- Date.from_iso8601(raw_day),
         true <- day in data.days and not Date.before?(day, data.today),
         person when not is_nil(person) <- Enum.find(data.performers, &(&1.id == id)) do
      {start, finish} =
        Enum.find_value(data.cells[{id, day}].actual.free, {nil, nil}, fn {_, until} = interval ->
          with instant when is_integer(instant) <- first_bookable_start(interval, data),
               true <- to_string(instant) == params["start"] do
            {instant, min(until, instant + 3_600_000_000)}
          else
            _ -> nil
          end
        end)

      %{person: person, day: day, start: start, finish: finish}
    else
      _ -> nil
    end
  end

  defp schedule_entry(_, _), do: nil

  defp first_bookable_start({from, to}, data) do
    step = data.branch.booking_step_minutes
    zone = data.branch.time_zone
    lower_bound = max(from, DateTime.to_unix(data.now, :microsecond))
    first_minute = div(lower_bound + 59_999_999, 60_000_000) * 60_000_000
    last_minute = min(to - 1, first_minute + step * 60_000_000)

    if first_minute <= last_minute do
      Enum.find(first_minute..last_minute//60_000_000, fn instant ->
        local = instant |> DateTime.from_unix!(:microsecond) |> DateTime.shift_zone!(zone)
        rem(local.hour * 60 + local.minute, step) == 0
      end)
    end
  end

  defp available_start(interval, _working, %{can_create_entry?: true} = data),
    do: first_bookable_start(interval, data)

  defp available_start({from, to}, working, data) do
    Enum.find_value(working, fn {left, right} ->
      window = {max(from, left), min(to, right)}
      if elem(window, 0) < elem(window, 1), do: first_bookable_start(window, data)
    end)
  end

  defp plan_label(:weekly), do: gettext("Недельный шаблон")
  defp plan_label(:dated), do: gettext("Смена на дату")
  defp plan_label(:off), do: gettext("Выходной")
  defp plan_label(:none), do: gettext("Не работает")

  defp plan_cell_label(person, day, cell, branch) do
    description =
      case cell.intervals do
        [] ->
          plan_label(cell.plan)

        intervals ->
          Enum.join(
            [
              plan_label(cell.plan),
              Enum.map_join(intervals, ", ", &interval_label(&1, branch)),
              human_minutes(cell.minutes)
            ],
            ", "
          )
      end

    gettext("%{employee}, %{day} · %{shift}",
      employee: person.name,
      day: Date.to_iso8601(day),
      shift: description
    )
  end

  defp profile_path(data, person),
    do: "/panel/companies/#{data.org.id}/locations/#{data.branch.id}/staff/#{person.id}"

  defp staff_selection(%{filters: %{staff: []}}), do: gettext("Все сотрудники")

  defp staff_selection(%{filters: %{staff: [id]}, all_performers: people}) do
    Enum.find_value(people, gettext("Выбрано: %{count}", count: 1), fn person ->
      if to_string(person.id) == id, do: person.name
    end)
  end

  defp staff_selection(data), do: gettext("Выбрано: %{count}", count: length(data.filters.staff))

  defp unique_values(people, field) do
    people
    |> Enum.map(&Map.get(&1, field))
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp schedule_legend(assigns) do
    ~H"""
    <ul class={["schedule-legend", @mode == :plan && "schedule-legend-plan"]} aria-label={gettext("Обозначения")}>
      <%= if @mode == :plan do %>
        <li :for={kind <- [:weekly, :dated, :off, :none]} data-plan={kind}>
          <i data-kind={kind} aria-hidden="true"></i>{plan_label(kind)}
        </li>
      <% else %>
        <li><i data-kind="booked" aria-hidden="true"></i>{gettext("Занят занятиями")}</li>
        <li><i data-kind="free" aria-hidden="true"></i>{gettext("Свободно")}</li>
        <li><i data-kind="blocked" aria-hidden="true"></i>{gettext("Недоступно")}</li>
      <% end %>
    </ul>
    """
  end

  defp plan_day(assigns) do
    editable? =
      assigns.data.can_edit? and
        (!assigns.data.pro? or Date.compare(assigns.day, assigns.data.today) != :lt)

    assigns =
      assign(assigns,
        trigger: "schedule-cell-#{assigns.person.id}-#{assigns.day}",
        editable?: editable?
      )

    ~H"""
    <div class="schedule-plan-day" data-plan={if @data.pro?, do: @cell.plan}>
      <SaladUI.Button.button :if={@editable?} id={@trigger} type="button" variant="outline" aria-haspopup="dialog"
        phx-click="open" phx-target="#schedule-day-editor-actions" phx-value-person={@person.id}
        phx-value-mode={if @cell.intervals == [], do: "add_day", else: "edit"} phx-value-day={@day} phx-value-trigger={@trigger}
        class={if @cell.intervals == [], do: "work-schedule-empty", else: "work-schedule-shift"}
        aria-label={plan_cell_label(@person, @day, @cell, @data.branch)}
        data-tooltip={plan_cell_label(@person, @day, @cell, @data.branch)}>
        <.plan_day_contents cell={@cell} pro?={@data.pro?} branch={@data.branch} editable />
      </SaladUI.Button.button>
      <div :if={!@editable?} class="schedule-plan-preview" aria-label={plan_cell_label(@person, @day, @cell, @data.branch)}>
        <.plan_day_contents cell={@cell} pro?={@data.pro?} branch={@data.branch} editable={false} />
      </div>
      <.link :if={@cell.exceptions} class="work-inline-link schedule-exception-link"
        navigate={JournalPaths.schedule_exceptions(@data.org, @data.branch.id, @day, @person.id)}>{gettext("Есть исключения")}</.link>
    </div>
    """
  end

  defp plan_day_contents(assigns) do
    ~H"""
    <%= cond do %>
      <% @cell.minutes > 0 -> %>
        <span :if={@pro?} class="schedule-shift-times">
          <span :for={interval <- @cell.intervals}>{interval_label(interval, @branch)}</span>
        </span>
        <small class="work-schedule-shift-mark">{short_duration(@cell.minutes)}</small>
      <% @cell.plan == :off && @pro? -> %>
        <span class="schedule-plan-empty-label">{plan_label(:off)}</span>
      <% true -> %>
        <span class="schedule-plan-empty-label">{if @editable, do: "+", else: "—"}</span>
    <% end %>
    """
  end

  defp short_duration(minutes) when rem(minutes, 60) == 0,
    do: gettext("%{hours} ч", hours: div(minutes, 60))

  defp short_duration(minutes),
    do: "#{div(minutes, 60)}:#{String.pad_leading(to_string(rem(minutes, 60)), 2, "0")}"

  defp actual_day(assigns) do
    upcoming? = not Date.before?(assigns.day, assigns.data.today)
    bookable? = upcoming? && (assigns.data.can_create_entry? || assigns.data.can_book?)
    fact = assigns.cell.actual

    booked =
      if space = assigns.data.filters.space,
        do: Enum.filter(fact.booked, &(&1.details.space_id == space)),
        else: fact.booked

    segments =
      [
        Enum.map(WorkScheduleActivities.blocks(booked), &{:booked, &1.interval, &1}),
        Enum.map(fact.reserved, &{:reserved, &1, nil}),
        Enum.map(fact.blocks, &{:blocked, &1, nil}),
        Enum.map(fact.free, &{:free, &1, nil})
      ]
      |> List.flatten()
      |> Enum.sort_by(&elem(&1, 1))

    assigns = assign(assigns, fact: fact, segments: segments, bookable?: bookable?)

    ~H"""
    <div class="schedule-actual-day" id={"schedule-actual-#{@person.id}-#{@day}"}>
      <.actual_shift :if={@cell.intervals != []} intervals={@cell.intervals}
        minutes={@cell.minutes} branch={@data.branch} />
      <span :if={@fact.outside} class="schedule-actual-note">{gettext("Вне графика")}</span>
      <%= for {kind, interval, entry} <- @segments do %>
        <% label = interval_label(interval, @data.branch) %>
        <% starts_at = if @bookable? && kind == :free, do: available_start(interval, @cell.intervals, @data) %>
        <WorkScheduleActivities.block :if={kind == :booked} block={entry} label={label}
          data={@data} person={@person} day={@day} drawer_base={path(@data, @data.query)} />
        <RitmicaWeb.WorkplaceControls.action_link :if={starts_at} id={entry_trigger(@person, @day, starts_at)}
          patch={if @data.can_create_entry?, do: entry_path(@data, @person, @day, starts_at)}
          navigate={if !@data.can_create_entry?, do: booking_path(@data, @person, @day, starts_at)}
          data-kind="free" variant="outline" class="schedule-actual-interval schedule-free-booking"
          aria-label={gettext("Записать в свободное время · %{name}, %{day} · %{interval}", name: @person.name, day: @day, interval: label)}>
          <.free_interval label={label} />
        </RitmicaWeb.WorkplaceControls.action_link>
        <span :if={kind != :booked && !starts_at} data-kind={kind} class="schedule-actual-interval"
          title={actual_label(kind)}>
          <.free_interval :if={kind == :free} label={label} />
          {if kind != :free, do: label}
        </span>
      <% end %>
      <RitmicaWeb.WorkplaceControls.action_link :if={@bookable?} id={entry_trigger(@person, @day, nil)}
        patch={if @data.can_create_entry?, do: entry_path(@data, @person, @day)}
        navigate={if !@data.can_create_entry?, do: booking_path(@data, @person, @day)}
        variant="outline" class="schedule-day-booking"
        aria-label={gettext("Новая запись · %{name}, %{day}", name: @person.name, day: @day)}>+ {gettext("Запись")}</RitmicaWeb.WorkplaceControls.action_link>
      <span :if={!@bookable? && @segments == []}
        class="schedule-plan-empty-label">—</span>
    </div>
    """
  end

  attr(:intervals, :list, required: true)
  attr(:minutes, :integer, required: true)
  attr(:branch, :map, required: true)

  defp actual_shift(assigns) do
    labels = Enum.map(assigns.intervals, &interval_label(&1, assigns.branch))
    duration = human_minutes(assigns.minutes)

    {lines, compact?} =
      case labels do
        [<<from::binary-size(2), ":00–", to::binary-size(2), ":00">>] ->
          {[from <> "–" <> to], rem(assigns.minutes, 60) == 0}

        _ ->
          {labels, false}
      end

    assigns =
      assign(assigns,
        lines: lines,
        compact?: compact?,
        duration: duration,
        detail: Enum.join(labels, ", ") <> " · " <> duration
      )

    ~H"""
    <div class="schedule-actual-shift" title={@detail}>
      <span class="work-sr-only">{@detail}</span>
      <span :for={line <- @lines} class="schedule-actual-shift-line" aria-hidden="true">
        {line}<span :if={length(@lines) == 1} class={unless @compact?, do: "schedule-actual-shift-duration"}> · {@duration}</span>
      </span>
    </div>
    """
  end

  attr(:label, :string, required: true)

  defp free_interval(assigns) do
    ~H"""
    <strong>{gettext("Свободно")}</strong>
    <span>{@label}</span>
    """
  end

  defp actual_label(:reserved), do: gettext("Резерв")
  defp actual_label(:blocked), do: gettext("Недоступно")
  defp actual_label(:free), do: gettext("Свободно")

  defp table_class(data) do
    [
      "work-schedule-table",
      data.pro? && "work-schedule-pro",
      data.view == "week" && "work-schedule-week"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" ")
  end

  defp schedule_total(assigns) do
    {count, duration} = period_total(assigns.data, assigns.person, assigns.period)
    assigns = assign(assigns, count: count, duration: duration)

    ~H"""
    <SaladUI.Table.table_cell class="work-schedule-person-total">
      <b>{if @data.mode == :actual, do: gettext("%{count} зап.", count: @count), else: gettext("%{count} дн.", count: @count)}</b>
      <span>{human_minutes(@duration)}</span>
    </SaladUI.Table.table_cell>
    """
  end

  defp compact_plan?(data), do: data.pro? && data.mode == :plan

  defp period_switch(assigns) do
    ~H"""
    <div class="schedule-switch schedule-view" role="group" aria-label={gettext("Период")}>
      <.link patch={view_path(@data, "week")} aria-current={if @data.view == "week", do: "true"}
        class={["work-button", @data.view == "week" && "is-current"]}>{gettext("Неделя")}</.link>
      <.link patch={view_path(@data, "month")} aria-current={if @data.view == "month", do: "true"}
        class={["work-button", @data.view == "month" && "is-current"]}>{gettext("Месяц")}</.link>
    </div>
    """
  end

  defp availability_switch(assigns) do
    ~H"""
    <div class="schedule-switch schedule-availability" role="group" aria-label={gettext("Смены")}>
      <.link :for={{label, value} <- [{gettext("Все"), ""}, {gettext("С графиком"), "with"}, {gettext("Без графика"), "without"}]}
        patch={path(@data, Map.put(@data.query, "availability", value))} aria-current={if @data.filters.availability == value, do: "true"}
        class={["work-button", @data.filters.availability == value && "is-current"]}>{label}</.link>
    </div>
    """
  end

  defp actual_filters(assigns) do
    ~H"""
    <div class="schedule-availability schedule-activity-controls">
      <div class="schedule-switch" role="group" aria-label={gettext("Занятость")}>
        <.link :for={{label, value} <- [{gettext("Все"), ""}, {gettext("Занят занятиями"), "busy"}, {gettext("Свободно"), "free"}]}
          patch={path(@data, Map.put(@data.query, "activity", value))}
          aria-current={if @data.filters.activity == value, do: "true"}
          class={["work-button", @data.filters.activity == value && "is-current"]}>{label}</.link>
      </div>
      <RitmicaWeb.FilterBar.select :if={length(@data.spaces) > 1} id="schedule-filter-space" name="space" label={gettext("Пространство")}
        value={@data.filters.space || ""} options={[{gettext("Все пространства"), ""} | Enum.map(@data.spaces, &{&1.name, &1.id})]} />
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="admin-screen work-schedule-screen">
      <RitmicaWeb.WorkplaceSidebar.shell actor={@actor} work_token={@work_token}
          organization={@data && @data.org} branch={@data && @data.branch}
          branches={if @data, do: @data.branches, else: []}
          section={:work_schedule} day={@data && @data.month}>
        <:header :let={routes}>
          <RitmicaWeb.AdminFields.page_header routes={routes} title={gettext("График работы")}>
            <:action :if={@data && @data.journal_return}>
              <RitmicaWeb.AdminFields.back_link navigate={@data.journal_return} label={gettext("Вернуться в журнал")} />
            </:action>
          </RitmicaWeb.AdminFields.page_header>
        </:header>
          <main class="work-main work-schedule-main">
            <RitmicaWeb.WorkplaceControls.alert :if={@error} kind="error">{@error}</RitmicaWeb.WorkplaceControls.alert>
            <div :if={@data} class="schedule-content">
              <div id="schedule-controls" class={["schedule-controls", @data.pro? && "schedule-controls-pro", @data.pro? && "schedule-controls-plan"]} phx-hook="ScheduleControls">
                <RitmicaWeb.FilterBar.form id="schedule-filters" phx-change="filter" phx-submit="filter" class="work-schedule-filter-form">
                  <% search_label = if @data.contact_search?, do: gettext("Имя, телефон или email"), else: gettext("Поиск по имени") %>
                  <AdminFields.field :if={@data.pro?} id="schedule-search" name="search" label={search_label}
                    type="search" value={@data.filters.search} phx-debounce="300" maxlength="160"
                    autocomplete="off" placeholder={search_label}
                    data-search-placeholder={search_label} data-search-short-placeholder={gettext("Поиск")}
                    data-phone-search={if @data.contact_search?, do: "true"} />
                  <RitmicaWeb.WorkplaceControls.button type="button" id="schedule-filter-toggle"
                    variant="outline" class={["schedule-filter-toggle", active_filters?(@data) && "has-filters"]}
                    aria-label={gettext("Фильтры")} aria-controls="schedule-filter-panel" {%{popovertarget: "schedule-filter-panel"}}>
                    <RitmicaWeb.JournalComponents.journal_icon name="settings-2" />
                    <span :if={@data.pro?}>{gettext("Фильтры")}</span>
                  </RitmicaWeb.WorkplaceControls.button>
                  <div id="schedule-filter-panel" class="schedule-filter-panel" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("popover")}>
                    <div class="schedule-filter-fields">
                      <div class="work-field">
                        <label for="schedule-staff-trigger">{gettext("Сотрудники")}</label>
                        <SaladUI.Button.button id="schedule-staff-trigger" type="button" variant="outline" class="work-filter-period-trigger"
                          {%{popovertarget: "schedule-staff-list"}} aria-controls="schedule-staff-list">
                          <span>{staff_selection(@data)}</span>
                          <svg width="15" height="15" aria-hidden="true"><use href="#ritmica-icon-chevron-down" /></svg>
                        </SaladUI.Button.button>
                        <div id="schedule-staff-list" popover="auto" class="work-schedule-people" role="group" aria-label={gettext("Сотрудники")}>
                          <RitmicaWeb.WorkplaceControls.action_link :if={@data.pro? && @data.all_performers != []}
                            patch={path(@data, Map.delete(@data.query, "staff"))}
                            variant="outline" class="schedule-all-staff"
                            aria-current={if @data.filters.staff == [], do: "true"}>
                            {gettext("Все сотрудники")}
                          </RitmicaWeb.WorkplaceControls.action_link>
                          <SaladUI.Label.label :for={person <- @data.all_performers}>
                            <RitmicaWeb.WorkplaceControls.checkbox name="staff[]" value={person.id} checked={to_string(person.id) in @data.filters.staff} />
                            <RitmicaWeb.StaffAvatar.avatar name={person.name} photo={person.thumbnail_data} />{person.name}
                          </SaladUI.Label.label>
                          <p :if={@data.all_performers == []} class="ritmica-empty-inline">{gettext("Нет сотрудников")}</p>
                        </div>
                      </div>
                      <RitmicaWeb.FilterBar.select id="schedule-filter-position" name="position" label={gettext("Должность")}
                        value={@data.filters.position} options={[{if(@data.pro?, do: gettext("Все должности"), else: gettext("Все")), ""} | Enum.map(unique_values(@data.all_performers, :position), &{&1, &1})]} />
                      <% specializations = unique_values(@data.all_performers, :specialization) %>
                      <RitmicaWeb.FilterBar.select :if={!@data.pro? && (specializations != [] || @data.filters.specialization != "")} id="schedule-filter-specialization" name="specialization" label={gettext("Специализация")}
                        value={@data.filters.specialization} options={[{gettext("Все"), ""} | Enum.map(specializations, &{&1, &1})]} />
                      <RitmicaWeb.WorkplaceControls.button :if={@data.pro? && active_filters?(@data)} type="button"
                        phx-click="reset_schedule_filters" variant="outline" class="schedule-reset"
                        aria-label={gettext("Сбросить")} data-tooltip={gettext("Сбросить")}>
                        <RitmicaWeb.JournalComponents.journal_icon name="x" />
                      </RitmicaWeb.WorkplaceControls.button>
                      <RitmicaWeb.WorkplaceControls.action_link :if={!@data.pro? && active_filters?(@data)} patch={path(@data, Map.take(@data.query, ~w(mode view date month)))}
                        variant="outline" class="schedule-reset" aria-label={gettext("Сбросить")} data-tooltip={gettext("Сбросить")}>
                        <RitmicaWeb.JournalComponents.journal_icon name="x" />
                      </RitmicaWeb.WorkplaceControls.action_link>
                    </div>
                    <.availability_switch :if={compact_plan?(@data)} data={@data} />
                    <.actual_filters :if={@data.mode == :actual} data={@data} />
                  </div>
                  <RitmicaWeb.FilterBar.sort :if={@data.mode == :actual} id="schedule-filter-sort"
                    value={@data.filters.sort} options={[{gettext("По имени"), ""}, {gettext("По занятому времени"), "busy"}, {gettext("По свободному времени"), "free"}]} />
                </RitmicaWeb.FilterBar.form>
                <div id="schedule-period" class="work-schedule-toolbar">
                  <div :if={@data.pro?} id="schedule-mode" class="schedule-switch schedule-mode" role="group" aria-label={gettext("План и факт")}>
                    <RitmicaWeb.WorkplaceControls.button :for={{mode, label} <- [plan: gettext("План"), actual: gettext("Факт")]}
                      type="button" variant="outline" phx-click="schedule_mode" phx-value-mode={mode}
                      aria-pressed={to_string(@data.mode == mode)} class={@data.mode == mode && "is-current"}>
                      {label}
                    </RitmicaWeb.WorkplaceControls.button>
                  </div>
                  <.period_switch data={@data} />
                  <nav class="journal-days" aria-label={gettext("Выбор периода")}>
                    <RitmicaWeb.WorkplaceControls.action_link :if={@data.today not in @data.days} patch={path(@data, selected_query(@data, @data.today))}
                      variant="outline" class="schedule-today">{gettext("Сегодня")}</RitmicaWeb.WorkplaceControls.action_link>
                    <div class="schedule-date-picker">
                      <.link patch={period_path(@data, -1)} class="journal-control journal-icon-control"
                        aria-label={if(@data.view == "week", do: gettext("Предыдущая неделя"), else: gettext("Предыдущий месяц"))}>
                        <RitmicaWeb.JournalComponents.journal_icon name="chevron-down" />
                      </.link>
                      <span class="schedule-period-label" aria-live="polite">
                        <span class="schedule-period-full">{hd(@data.periods).label}</span>
                        <span :if={@data.view == "week"} class="schedule-week-short">{Elixir.Calendar.strftime(hd(@data.days), "%d.%m")}–{Elixir.Calendar.strftime(List.last(@data.days), "%d.%m")}</span>
                      </span>
                      <.link patch={period_path(@data, 1)} class="journal-control journal-icon-control"
                        aria-label={if(@data.view == "week", do: gettext("Следующая неделя"), else: gettext("Следующий месяц"))}>
                        <RitmicaWeb.JournalComponents.journal_icon name="chevron-down" />
                      </.link>
                    </div>
                  </nav>
                </div>
              </div>
              <.schedule_legend :if={@data.pro?} mode={@data.mode} />
              <RitmicaWeb.WorkplaceControls.toast :if={@notice && @data.mode == :actual} id="work-schedule-entry-saved" kind="success">
                {@notice}
              </RitmicaWeb.WorkplaceControls.toast>
              <% entry = schedule_entry(@data, @params) %>
              <RitmicaWeb.WorkplaceControls.editor_dialog :if={entry} id="work-schedule-entry" phx-hook="GroupSheet"
                class="schedule-session-editor" title={gettext("Создание персонального занятия")}
                close_path={path(@data, @data.query)}
                data-return-focus={entry_trigger(entry.person, entry.day, entry.start)}
                data-return-focus-fallback={entry_trigger(entry.person, entry.day, nil)}>
                <.live_component module={RitmicaWeb.WorkScheduleEntry} id={"work-schedule-entry-#{entry.person.id}-#{entry.day}-#{entry.start}"}
                  actor={@actor} work_token={@work_token} branch={@data.branch} org={@data.org} people={@data.all_performers}
                  today={@data.today} entry={entry} close_path={path(@data, @data.query)} />
              </RitmicaWeb.WorkplaceControls.editor_dialog>
              <%= if @data.mode == :actual && @params["record"] do %>
                <% drawer_base = path(@data, @data.query) %>
                <ScheduleDrawer.session_drawer
                  data={ScheduleDrawer.session(@actor, @data.org, @data.branch, @params)}
                  base={drawer_base} params={@params} actor={@actor} work_token={@work_token}
                  trigger={@params["record_focus"]} />
                <ScheduleDrawer.visit_drawer
                  record={ScheduleDrawer.visit(@actor, @data.org, @data.branch, @params)}
                  data={@data} base={drawer_base} params={@params} actor={@actor} work_token={@work_token}
                  purpose={assigns[:purpose]} trigger={@params["record_focus"]} />
              <% end %>
              <.live_component :if={@data.can_edit? && @data.mode == :plan} module={RitmicaWeb.SidebarStaff} id="schedule-day-editor" actor={@actor}
                work_token={@work_token} org={@data.org.id} branch={@data.branch}
                access={@data.org} performers={if compact_plan?(@data), do: @data.all_performers, else: @data.performers}
                on_saved={:workday_saved} />
              <div class="work-schedule-table-wrap" id="schedule-grid" phx-hook="ScheduleGrid" data-period={hd(@data.days)}
                data-mode={@data.mode}>
                <SaladUI.Table.table class={table_class(@data)}>
                  <SaladUI.Table.table_header>
                    <SaladUI.Table.table_row>
                      <SaladUI.Table.table_head {%{scope: "col", rowspan: "2"}}>{gettext("Сотрудники")} <small>{length(@data.performers)}</small></SaladUI.Table.table_head>
                      <SaladUI.Table.table_head :if={@data.pro?} {%{scope: "col", rowspan: "2"}} class="work-schedule-total-heading">{gettext("Всего")}</SaladUI.Table.table_head>
                      <SaladUI.Table.table_head :for={period <- @data.periods} {%{scope: "colgroup", colspan: length(period.days) + if(@data.pro?, do: 0, else: 1)}}
                        class={if @data.pro?, do: "schedule-period-heading"}>
                        <%= if @data.pro? do %><span>{period.label}</span><% else %>{period.label}<% end %>
                      </SaladUI.Table.table_head>
                    </SaladUI.Table.table_row>
                    <SaladUI.Table.table_row>
                      <%= for period <- @data.periods do %>
                        <SaladUI.Table.table_head :for={day <- period.days} aria-current={if day == @data.today, do: "date"}
                          class={if @data.pro? && Date.day_of_week(day) in [6, 7], do: "is-weekend"} {%{scope: "col"}}>
                          <b>{day.day}</b><span>{weekday(day)}</span>
                          <small :if={!@data.pro?}>{workers_on(@data, day)}</small>
                        </SaladUI.Table.table_head>
                        <SaladUI.Table.table_head :if={!@data.pro?} {%{scope: "col"}} class="work-schedule-total-heading">{gettext("Всего")}</SaladUI.Table.table_head>
                      <% end %>
                    </SaladUI.Table.table_row>
                  </SaladUI.Table.table_header>
                  <SaladUI.Table.table_body>
                    <SaladUI.Table.table_row :for={person <- @data.performers}>
                      <SaladUI.Table.table_head {%{scope: "row"}}>
                        <.link :if={!Permissions.own_only?(@data.org)} navigate={profile_path(@data, person)} class="table-entity-link"><span class="staff-person-label"><RitmicaWeb.StaffAvatar.avatar name={person.name} photo={person.thumbnail_data} />{person.name}</span></.link>
                        <span :if={Permissions.own_only?(@data.org)} class="staff-person-label"><RitmicaWeb.StaffAvatar.avatar name={person.name} photo={person.thumbnail_data} />{person.name}</span>
                        <small :if={person.position}>{person.position}</small>
                      </SaladUI.Table.table_head>
                      <%= for period <- @data.periods do %>
                        <.schedule_total :if={@data.pro?} data={@data} person={person} period={period} />
                        <SaladUI.Table.table_cell :for={day <- period.days}
                          class={if @data.pro? && Date.day_of_week(day) in [6, 7], do: "is-weekend"}>
                          <.actual_day :if={@data.mode == :actual} data={@data} day={day} person={person} cell={@data.cells[{person.id, day}]} />
                          <.plan_day :if={@data.mode == :plan} data={@data} day={day} person={person} cell={@data.cells[{person.id, day}]} />
                        </SaladUI.Table.table_cell>
                        <.schedule_total :if={!@data.pro?} data={@data} person={person} period={period} />
                      <% end %>
                    </SaladUI.Table.table_row>
                    <SaladUI.Table.table_row :if={@data.performers == []}>
                      <SaladUI.Table.table_cell {%{colspan: length(@data.days) + length(@data.periods) + 1}} class="work-schedule-none ritmica-empty">{gettext("По выбранным фильтрам сотрудников нет.")}</SaladUI.Table.table_cell>
                    </SaladUI.Table.table_row>
                  </SaladUI.Table.table_body>
                </SaladUI.Table.table>
              </div>
            </div>
          </main>
      </RitmicaWeb.WorkplaceSidebar.shell>
    </div>
    """
  end
end

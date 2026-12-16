defmodule RitmicaWeb.WorkScheduleLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  alias Ritmica.{Organizations, Permissions, Scheduling, Spaces, Workplace}
  alias Ritmica.Scheduling.{Calendar, Window, Windows, WorkScheduleFacts}
  alias RitmicaWeb.{AdminFields, GroupsLive, JournalPaths, ScheduleDrawer, WorkScheduleActivities}
  import WorkScheduleActivities, only: [interval_label: 2]

  @filter_params ~w(staff position specialization search availability activity sort space)
  @pro_url_exclusions ~w(search specialization)

  defp localized_months(),
    do: [
      gettext("январь"),
      gettext("февраль"),
      gettext("март"),
      gettext("апрель"),
      gettext("май"),
      gettext("июнь"),
      gettext("июль"),
      gettext("август"),
      gettext("сентябрь"),
      gettext("октябрь"),
      gettext("ноябрь"),
      gettext("декабрь")
    ]

  defp localized_months_of_date(),
    do: [
      gettext("января"),
      gettext("февраля"),
      gettext("марта"),
      gettext("апреля"),
      gettext("мая"),
      gettext("июня"),
      gettext("июля"),
      gettext("августа"),
      gettext("сентября"),
      gettext("октября"),
      gettext("ноября"),
      gettext("декабря")
    ]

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

    to =
      if id,
        do: ScheduleDrawer.path(base, :visit, id, ScheduleDrawer.visit_context(params)),
        else: ScheduleDrawer.visit_return(base, params)

    {:noreply, push_patch(socket, to: to, replace: true)}
  end

  def handle_info({:journal_editor_closed, _}, %{assigns: %{data: data, params: params}} = socket)
      when not is_nil(data),
      do:
        {:noreply,
         push_patch(socket,
           to: ScheduleDrawer.visit_return(path(data, data.query), params),
           replace: true
         )}

  def handle_info({:work_schedule_entry_saved, booked?}, %{assigns: %{data: data}} = socket) do
    notice =
      if booked?, do: gettext("Клиент записан."), else: gettext("Занятие создано без клиента.")

    {:noreply,
     socket |> assign(notice: notice) |> push_patch(to: path(data, data.query), replace: true)}
  end

  @impl true
  def handle_event("filter", params, socket) do
    cond do
      not authorized?(socket) ->
        {:noreply, redirect(socket, to: "/admin/sign-in")}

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
    if data && data.pro? && authorized?(socket) do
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
       Map.drop(params, @pro_url_exclusions)}
    else
      {socket, params}
    end
  end

  defp filter_patch(socket, data, values) do
    to = path(data, values)

    legacy_filter? =
      data.pro? &&
        Enum.any?(@pro_url_exclusions, &Map.has_key?(socket.assigns.params, &1))

    if to == path(data, data.query) and not legacy_filter?,
      do: refresh(socket),
      else: push_patch(socket, to: to, replace: true)
  end

  defp refresh(socket) do
    if authorized?(socket) do
      case load(socket.assigns.actor, socket.assigns.params, socket.assigns.staff_search) do
        {:ok, data} ->
          assign(socket, data: data, error: nil)

        {:error, :staff_profile_required} ->
          assign(socket,
            data: nil,
            error:
              gettext(
                "Для работы нужна активная карточка сотрудника в доступном вам филиале. Обратитесь к владельцу организации."
              )
          )

        {:error, _} ->
          assign(socket, data: nil, error: gettext("График недоступен."))
      end
    else
      redirect(socket, to: "/admin/sign-in")
    end
  end

  defp authorized?(socket) do
    %{actor: actor, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, "staff"))
  end

  defp load(actor, %{"org" => raw_org, "branch" => raw_branch} = params, staff_search) do
    org_id = AdminFields.id(raw_org)
    branch_id = AdminFields.id(raw_branch)

    with {:ok, organizations} <- Organizations.list_for_account(actor),
         %{id: ^org_id} = org <- Enum.find(organizations, &(&1.id == org_id)),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         true <-
           branches != [] || !Permissions.own_only?(org) || {:error, :staff_profile_required},
         %{id: ^branch_id} = branch <- Enum.find(branches, &(&1.id == branch_id)),
         {:ok, {performers, rules}} <- Scheduling.work_schedule(actor, org_id, branch_id) do
      now = DateTime.utc_now()
      today = Calendar.local_date(now, branch)
      anchor = parse_date(params["date"], today)
      month = parse_month(params["month"], anchor)
      view = if params["view"] == "week", do: "week", else: "month"
      pro? = org.mode == :pro
      mode = if pro? && params["mode"] == "actual", do: :actual, else: :plan
      params = if pro?, do: Map.drop(params, @pro_url_exclusions), else: params

      spaces =
        if mode == :actual do
          case Spaces.list_spaces(actor, org_id, branch_id) do
            {:ok, spaces} -> spaces
            _ -> []
          end
        else
          []
        end

      params =
        if Enum.any?(spaces, &(&1.id == AdminFields.id(params["space"]))),
          do: params,
          else: Map.delete(params, "space")

      query = Map.merge(Map.take(params, ~w(date month view mode journal)), filter_query(params))
      filters = filters(if pro?, do: Map.put(params, "search", staff_search), else: params)
      contact_search? = pro? and Permissions.available?(org, :manage)
      contact_matches = contact_matches(contact_search?, actor, org_id, branch_id, filters.search)
      periods = periods(month, anchor, view)
      days = Enum.flat_map(periods, & &1.days)
      filtered = filter_performers(performers, filters, contact_matches, pro?)
      date_range = Date.range(hd(days), List.last(days))
      people_ids = Enum.map(filtered, & &1.id)

      with {:ok, windows} <- schedule_windows(actor, org_id, branch_id, date_range, people_ids),
           {:ok, facts} <- schedule_facts(mode, actor, org_id, branch_id, people_ids, date_range) do
        by_person = Enum.group_by(windows, & &1.performer_id)

        cells =
          for person <- filtered, day <- days, into: %{} do
            {left, right} = Calendar.bounds(day, branch)

            exceptions =
              Enum.filter(
                Map.get(by_person, person.id, []),
                &(DateTime.before?(&1.starts_at, right) and DateTime.after?(&1.ends_at, left))
              )

            person_rules = Map.get(rules, person.id, [])
            intervals = Calendar.working(branch, day, person_rules, exceptions)

            manual_intervals =
              if mode == :actual and Windows.calculated?(org),
                do: Calendar.manual_session_intervals(branch, day, person_rules),
                else: []

            actual =
              actual_cell(
                mode,
                facts[{person.id, day}],
                intervals,
                exceptions,
                {left, right},
                manual_intervals
              )

            {{person.id, day},
             %{
               intervals: intervals,
               minutes: minutes(intervals),
               exceptions: exceptions != [],
               plan: plan_kind(person_rules, day, intervals),
               actual: actual
             }}
          end

        {:ok,
         %{
           org: org,
           branch: branch,
           branches: branches,
           spaces: spaces,
           pro?: pro?,
           can_edit?: Permissions.available?(org, :edit_schedule),
           can_book?:
             Permissions.available?(org, :book) and Permissions.available?(org, :journal),
           can_create_entry?: mode == :actual and GroupsLive.can_schedule?(org, :personal),
           performers: filter_activity(filtered, days, cells, mode, filters),
           all_performers: performers,
           days: days,
           periods: periods,
           cells: cells,
           month: month,
           today: today,
           now: now,
           anchor: anchor,
           view: view,
           mode: mode,
           filters: filters,
           contact_search?: contact_search?,
           journal_return: journal_return(org_id, branch_id, params["journal"]),
           query: query
         }}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  defp schedule_windows(_, _, _, _, []), do: {:ok, []}

  defp schedule_windows(actor, org, branch, dates, people),
    do: Windows.list(actor, org, branch, dates, people, :schedule)

  defp schedule_facts(:plan, _, _, _, _, _), do: {:ok, %{}}
  defp schedule_facts(:actual, _, _, _, [], _), do: {:ok, %{}}

  defp schedule_facts(:actual, actor, org, branch, people, dates),
    do: WorkScheduleFacts.list(actor, org, branch, people, dates)

  defp actual_cell(:plan, _, _, _, _, _), do: nil

  defp actual_cell(:actual, facts, intervals, windows, {day_start, day_end}, manual_intervals) do
    left = DateTime.to_unix(day_start, :microsecond)
    right = DateTime.to_unix(day_end, :microsecond)

    closures =
      for %Window{kind: :closed, starts_at: from, ends_at: to} <- windows do
        {max(left, DateTime.to_unix(from, :microsecond)),
         min(right, DateTime.to_unix(to, :microsecond))}
      end

    WorkScheduleFacts.summarize(facts || [], intervals, closures, manual_intervals)
  end

  defp plan_kind(rules, day, intervals) do
    effective = Calendar.effective_rules(rules, day)

    cond do
      Enum.any?(effective, &(&1.kind == :closed)) -> :off
      Enum.any?(effective, &(&1.day == day && &1.kind == :shift)) -> :dated
      Enum.any?(effective, &(&1.kind == :shift)) or intervals != [] -> :weekly
      true -> :none
    end
  end

  defp filter_activity(people, days, cells, :plan, %{availability: value})
       when value in ["with", "without"] do
    Enum.filter(people, fn person ->
      Enum.any?(days, &(cells[{person.id, &1}].minutes > 0)) == (value == "with")
    end)
  end

  defp filter_activity(people, _days, _cells, :actual, %{activity: "", sort: "", space: nil}),
    do: people

  defp filter_activity(people, days, cells, :actual, filters) do
    counts =
      Map.new(people, fn person ->
        amounts =
          Enum.reduce(days, {0, 0}, fn day, {busy, free} ->
            fact = cells[{person.id, day}].actual
            {busy + fact.occupied_minutes, free + fact.free_minutes}
          end)

        {person.id, amounts}
      end)

    people
    |> Enum.filter(fn person ->
      {busy, free} = counts[person.id]

      (filters.activity != "busy" or busy > 0) and (filters.activity != "free" or free > 0) and
        (is_nil(filters.space) or
           Enum.any?(days, fn day ->
             Enum.any?(
               cells[{person.id, day}].actual.booked,
               &(&1.details.space_id == filters.space)
             )
           end))
    end)
    |> sort_actual(counts, filters.sort)
  end

  defp filter_activity(people, _, _, _, _), do: people

  defp sort_actual(people, counts, "busy"), do: Enum.sort_by(people, &(-elem(counts[&1.id], 0)))
  defp sort_actual(people, counts, "free"), do: Enum.sort_by(people, &(-elem(counts[&1.id], 1)))
  defp sort_actual(people, _counts, _), do: people

  defp journal_return(org, branch, query) when is_binary(query) and byte_size(query) <= 4096,
    do:
      RitmicaWeb.JournalPaths.journal_path(
        org,
        branch,
        Map.take(URI.decode_query(query), RitmicaWeb.JournalPaths.filter_keys())
      )

  defp journal_return(_, _, _), do: nil

  defp parse_date(raw, fallback) when is_binary(raw) do
    case Date.from_iso8601(raw) do
      {:ok, date} -> date
      _ -> fallback
    end
  end

  defp parse_date(_, fallback), do: fallback

  defp parse_month(raw, fallback) when is_binary(raw) do
    with [year, month] <- String.split(raw, "-"),
         {year, ""} <- Integer.parse(year),
         {month, ""} <- Integer.parse(month),
         {:ok, date} <- Date.new(year, month, 1) do
      date
    else
      _ -> beginning_of_month(fallback)
    end
  end

  defp parse_month(_, fallback), do: beginning_of_month(fallback)
  defp beginning_of_month(date), do: %{date | day: 1}

  defp periods(_, anchor, "week") do
    start = Date.add(anchor, 1 - Date.day_of_week(anchor))
    finish = Date.add(start, 6)

    [
      %{
        label: week_label(start, finish),
        days: Enum.map(0..6, &Date.add(start, &1))
      }
    ]
  end

  defp periods(month, _, "month") do
    [
      %{
        label: month_label(month),
        days: Enum.to_list(Date.range(month, Date.end_of_month(month)))
      }
    ]
  end

  defp filters(params) do
    %{
      staff:
        case params["staff"] do
          value when is_binary(value) -> String.split(value, ",", trim: true)
          value when is_list(value) -> value
          _ -> []
        end,
      position: params["position"] || "",
      specialization: params["specialization"] || "",
      search: search_value(params["search"]),
      activity: if(params["activity"] in ["busy", "free"], do: params["activity"], else: ""),
      space: AdminFields.id(params["space"]),
      sort: if(params["sort"] in ["busy", "free"], do: params["sort"], else: ""),
      availability:
        if(params["availability"] in ["with", "without"], do: params["availability"], else: "")
    }
  end

  defp visible_filter_keys(%{mode: :actual}), do: ~w(staff position search activity sort space)a
  defp visible_filter_keys(_), do: ~w(staff position specialization search availability)a

  defp active_filters?(data) do
    keys = visible_filter_keys(data)
    Map.take(data.filters, keys) != Map.take(filters(%{}), keys)
  end

  defp filter_query(params) do
    params
    |> Map.take(@filter_params)
    |> Map.filter(fn
      {"staff", values} when is_list(values) -> Enum.all?(values, &is_binary/1)
      {_, value} -> is_binary(value)
    end)
    |> then(fn query ->
      if Map.has_key?(query, "search"),
        do: Map.update!(query, "search", &search_value/1),
        else: query
    end)
  end

  defp search_value(value) when is_binary(value), do: String.slice(value, 0, 160) |> String.trim()
  defp search_value(_), do: ""

  defp contact_matches(true, actor, org, branch, search) when search != "" do
    case Scheduling.work_schedule_contact_matches(actor, org, branch, search) do
      {:ok, ids} -> ids
      {:error, _} -> MapSet.new()
    end
  end

  defp contact_matches(_, _, _, _, _), do: MapSet.new()

  defp filter_performers(performers, filters, contact_matches, plan?) do
    search = search_name(filters.search, plan?)

    Enum.filter(performers, fn person ->
      (filters.staff == [] or to_string(person.id) in filters.staff) and
        (filters.position == "" or person.position == filters.position) and
        (filters.specialization == "" or person.specialization == filters.specialization) and
        (search == "" or String.contains?(search_name(person.name, plan?), search) or
           MapSet.member?(contact_matches, person.id))
    end)
  end

  defp search_name(name, true) do
    name |> String.normalize(:nfc) |> String.downcase() |> String.replace("ё", "е")
  end

  defp search_name(name, _), do: String.downcase(name)

  defp minutes(intervals) do
    Enum.reduce(intervals, 0, fn {from, to}, sum -> sum + div(to - from, 60_000_000) end)
  end

  defp path(data, params) do
    query =
      Map.merge(Map.take(data.query, ["journal"]), params)
      |> Enum.reject(fn {_key, value} -> value in [nil, "", []] end)
      |> Enum.map(fn {key, value} ->
        {key, if(is_list(value), do: Enum.join(value, ","), else: value)}
      end)
      |> URI.encode_query()

    base = "/admin/organizations/#{data.org.id}/branches/#{data.branch.id}/work-schedule"
    if query == "", do: base, else: base <> "?" <> query
  end

  defp mode_path(data, mode) do
    data.query
    |> Map.put("mode", if(mode == :actual, do: "actual"))
    |> then(&path(data, &1))
  end

  defp selected_query(data, date) do
    Map.merge(data.query, %{"date" => Date.to_iso8601(date), "month" => month_value(date)})
  end

  defp view_path(data, "week") do
    date =
      if data.view == "month" and month_value(data.anchor) != month_value(data.month),
        do: data.month,
        else: data.anchor

    path(data, selected_query(data, date) |> Map.put("view", "week"))
  end

  defp view_path(data, "month") do
    date = if data.view == "week", do: data.anchor, else: data.month
    path(data, selected_query(data, date) |> Map.put("view", "month"))
  end

  defp period_path(%{view: "week"} = data, offset) do
    path(data, selected_query(data, Date.add(data.anchor, offset * 7)))
  end

  defp period_path(data, offset) do
    path(data, selected_query(data, Date.shift(data.month, month: offset)))
  end

  defp month_value(date), do: "#{date.year}-#{String.pad_leading(to_string(date.month), 2, "0")}"
  defp month_label(date), do: Enum.at(localized_months(), date.month - 1) <> " #{date.year}"
  defp weekday(date), do: Enum.at(localized_weekdays(), Date.day_of_week(date) - 1)

  defp week_label(%{month: same, year: year} = first, %{month: same, year: year} = last),
    do: "#{first.day}–#{day_month(last)} #{year}"

  defp week_label(%{year: year} = first, %{year: year} = last),
    do: "#{day_month(first)} – #{day_month(last)} #{year}"

  defp week_label(first, last),
    do: "#{day_month(first)} #{first.year} – #{day_month(last)} #{last.year}"

  defp day_month(date), do: "#{date.day} #{Enum.at(localized_months_of_date(), date.month - 1)}"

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
    do: "/admin/organizations/#{data.org.id}/branches/#{data.branch.id}/staff/#{person.id}"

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
        <.link :if={starts_at} id={entry_trigger(@person, @day, starts_at)}
          patch={if @data.can_create_entry?, do: entry_path(@data, @person, @day, starts_at)}
          navigate={if !@data.can_create_entry?, do: booking_path(@data, @person, @day, starts_at)}
          data-kind="free" class="work-button work-outline schedule-actual-interval schedule-free-booking"
          aria-label={gettext("Записать в свободное время · %{name}, %{day} · %{interval}", name: @person.name, day: @day, interval: label)}>
          <.free_interval label={label} />
        </.link>
        <span :if={kind != :booked && !starts_at} data-kind={kind} class="schedule-actual-interval"
          title={actual_label(kind)}>
          <.free_interval :if={kind == :free} label={label} />
          {if kind != :free, do: label}
        </span>
      <% end %>
      <.link :if={@bookable?} id={entry_trigger(@person, @day, nil)}
        patch={if @data.can_create_entry?, do: entry_path(@data, @person, @day)}
        navigate={if !@data.can_create_entry?, do: booking_path(@data, @person, @day)}
        class="work-button work-outline schedule-day-booking"
        aria-label={gettext("Новая запись · %{name}, %{day}", name: @person.name, day: @day)}>+ {gettext("Запись")}</.link>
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

  defp mode_switch(assigns) do
    ~H"""
    <div class="schedule-switch schedule-mode" role="group" aria-label={gettext("План и факт")}>
      <.link patch={mode_path(@data, :plan)} aria-current={if @data.mode == :plan, do: "true"}
        class={["work-button", @data.mode == :plan && "is-current"]}>{gettext("План")}</.link>
      <.link patch={mode_path(@data, :actual)} aria-current={if @data.mode == :actual, do: "true"}
        class={["work-button", @data.mode == :actual && "is-current"]}>{gettext("Факт")}</.link>
    </div>
    """
  end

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
      <RitmicaWeb.FilterBar.select id="schedule-filter-space" name="space" label={gettext("Пространство")}
        value={@data.filters.space || ""} options={[{gettext("Все пространства"), ""} | Enum.map(@data.spaces, &{&1.name, &1.id})]} />
      <div class="schedule-sort">
        <RitmicaWeb.FilterBar.select id="schedule-filter-sort" name="sort" label={gettext("Сортировка")}
          value={@data.filters.sort} options={[{gettext("По имени"), ""}, {gettext("По занятому времени"), "busy"}, {gettext("По свободному времени"), "free"}]} />
      </div>
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="admin-screen work-schedule-screen">
      <div class="work-shell">
        <RitmicaWeb.WorkplaceSidebar.sidebar actor={@actor} work_token={@work_token}
          organization={@data && @data.org} branch={@data && @data.branch}
          branches={if @data, do: @data.branches, else: []}
          section={:work_schedule} day={@data && @data.month} />
        <div class="work-workspace">
      <RitmicaWeb.AdminFields.page_header title={gettext("График работы")} />

          <main class="work-main work-schedule-main">
            <p :if={@error} class="work-alert work-alert-error" role="alert">{@error}</p>
            <div :if={@data} class="schedule-content">
              <.link :if={@data.journal_return} navigate={@data.journal_return} class="work-button work-outline">{gettext("Вернуться в журнал")}</.link>
              <div id="schedule-controls" class={["schedule-controls", @data.pro? && "schedule-controls-pro", @data.pro? && "schedule-controls-plan"]} phx-hook="ScheduleControls">
                <.mode_switch :if={@data.pro?} data={@data} />
                <RitmicaWeb.FilterBar.form id="schedule-filters" phx-change="filter" phx-submit="filter" class="work-schedule-filter-form">
                  <% search_label = if @data.contact_search?, do: gettext("Имя, телефон или email"), else: gettext("Поиск по имени") %>
                  <AdminFields.field :if={@data.pro?} id="schedule-search" name="search" label={search_label}
                    type="search" value={@data.filters.search} phx-debounce="300" maxlength="160"
                    autocomplete="off" placeholder={search_label}
                    data-search-placeholder={search_label} data-search-short-placeholder={gettext("Поиск")}
                    data-phone-search={if @data.contact_search?, do: "true"} />
                  <SaladUI.Button.button type="button" id="schedule-filter-toggle" variant="outline"
                    class={["work-button work-outline schedule-filter-toggle", active_filters?(@data) && "has-filters"]}
                    aria-label={gettext("Фильтры")} aria-controls="schedule-filter-panel" {%{popovertarget: "schedule-filter-panel"}}>
                    <RitmicaWeb.JournalComponents.journal_icon name="settings-2" />
                    <span :if={@data.pro?}>{gettext("Фильтры")}</span>
                  </SaladUI.Button.button>
                  <div id="schedule-filter-panel" class="schedule-filter-panel" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("popover")}>
                    <div class="schedule-filter-fields">
                      <div class="work-field">
                        <label for="schedule-staff-trigger">{gettext("Сотрудники")}</label>
                        <SaladUI.Button.button id="schedule-staff-trigger" type="button" variant="outline" class="work-filter-period-trigger"
                          {%{popovertarget: "schedule-staff-list"}} aria-controls="schedule-staff-list">
                          <span>{staff_selection(@data)}</span>
                          <svg width="15" height="15" aria-hidden="true"><use href="/work-assets/vendor/lucide.svg#chevron-down" /></svg>
                        </SaladUI.Button.button>
                        <div id="schedule-staff-list" popover="auto" class="work-schedule-people" role="group" aria-label={gettext("Сотрудники")}>
                          <.link :if={@data.pro? && @data.all_performers != []}
                            patch={path(@data, Map.delete(@data.query, "staff"))}
                            class="work-button work-outline schedule-all-staff"
                            aria-current={if @data.filters.staff == [], do: "true"}>
                            {gettext("Все сотрудники")}
                          </.link>
                          <SaladUI.Label.label :for={person <- @data.all_performers}>
                            <RitmicaWeb.WorkplaceControls.checkbox name="staff[]" value={person.id} checked={to_string(person.id) in @data.filters.staff} />
                            <RitmicaWeb.StaffAvatar.avatar name={person.name} photo={person.thumbnail_data} />{person.name}
                          </SaladUI.Label.label>
                          <p :if={@data.all_performers == []}>{gettext("Нет сотрудников")}</p>
                        </div>
                      </div>
                      <RitmicaWeb.FilterBar.select id="schedule-filter-position" name="position" label={gettext("Должность")}
                        value={@data.filters.position} options={[{if(@data.pro?, do: gettext("Все должности"), else: gettext("Все")), ""} | Enum.map(unique_values(@data.all_performers, :position), &{&1, &1})]} />
                      <% specializations = unique_values(@data.all_performers, :specialization) %>
                      <RitmicaWeb.FilterBar.select :if={!@data.pro? && (specializations != [] || @data.filters.specialization != "")} id="schedule-filter-specialization" name="specialization" label={gettext("Специализация")}
                        value={@data.filters.specialization} options={[{gettext("Все"), ""} | Enum.map(specializations, &{&1, &1})]} />
                      <SaladUI.Button.button :if={@data.pro? && active_filters?(@data)} type="button" variant="outline"
                        phx-click="reset_schedule_filters" class="work-button work-outline schedule-reset"
                        aria-label={gettext("Сбросить")} data-tooltip={gettext("Сбросить")}>
                        <RitmicaWeb.JournalComponents.journal_icon name="x" />
                      </SaladUI.Button.button>
                      <.link :if={!@data.pro? && active_filters?(@data)} patch={path(@data, Map.take(@data.query, ~w(mode view date month)))}
                        class="work-button work-outline schedule-reset" aria-label={gettext("Сбросить")} data-tooltip={gettext("Сбросить")}>
                        <RitmicaWeb.JournalComponents.journal_icon name="x" />
                      </.link>
                    </div>
                    <.availability_switch :if={compact_plan?(@data)} data={@data} />
                    <.actual_filters :if={@data.mode == :actual} data={@data} />
                  </div>
                </RitmicaWeb.FilterBar.form>
                <div id="schedule-period" class="work-schedule-toolbar">
                  <.period_switch data={@data} />
                  <nav class="journal-days" aria-label={gettext("Выбор периода")}>
                    <.link :if={@data.today not in @data.days} patch={path(@data, selected_query(@data, @data.today))}
                      class="work-button work-outline schedule-today">{gettext("Сегодня")}</.link>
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
              <RitmicaWeb.WorkplaceControls.dialog :if={entry} id="work-schedule-entry" phx-hook="GroupSheet"
                class="work-sheet schedule-session-editor" aria-label={gettext("Создание персонального занятия")}
                data-return-focus={entry_trigger(entry.person, entry.day, entry.start)}
                data-return-focus-fallback={entry_trigger(entry.person, entry.day, nil)}>
                <.link patch={path(@data, @data.query)} replace data-group-close
                  aria-label={gettext("Закрыть")} class="ritmica-dialog-close"></.link>
                <.live_component module={RitmicaWeb.WorkScheduleEntry} id={"work-schedule-entry-#{entry.person.id}-#{entry.day}-#{entry.start}"}
                  actor={@actor} work_token={@work_token} branch={@data.branch} org={@data.org} people={@data.all_performers}
                  today={@data.today} entry={entry} close_path={path(@data, @data.query)} />
              </RitmicaWeb.WorkplaceControls.dialog>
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
                        <.link :if={!Permissions.own_only?(@data.org)} navigate={profile_path(@data, person)}><span class="staff-person-label"><RitmicaWeb.StaffAvatar.avatar name={person.name} photo={person.thumbnail_data} />{person.name}</span></.link>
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
                      <SaladUI.Table.table_cell {%{colspan: length(@data.days) + length(@data.periods) + 1}} class="work-schedule-none">{gettext("По выбранным фильтрам сотрудников нет.")}</SaladUI.Table.table_cell>
                    </SaladUI.Table.table_row>
                  </SaladUI.Table.table_body>
                </SaladUI.Table.table>
              </div>
            </div>
          </main>
        </div>
      </div>
    </div>
    """
  end
end

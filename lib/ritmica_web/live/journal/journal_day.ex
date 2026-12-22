defmodule RitmicaWeb.WorkplaceLive.JournalDay do
  @moduledoc false
  import Phoenix.Component
  alias Ritmica.CalendarFeed
  alias RitmicaWeb.GroupNavigation
  alias RitmicaWeb.JournalCalendarData
  alias RitmicaWeb.SpaceCalendar
  import RitmicaWeb.WorkplaceLive.JournalFilters
  import RitmicaWeb.JournalComponents

  @views %{"day" => :day, "week" => :week, "list" => :list}
  def load_journal(socket, org, branch_id, params) do
    a = socket.assigns

    selection =
      params
      |> Map.take(RitmicaWeb.JournalPaths.filter_keys() -- ~w(color scale mobile_space))
      |> Map.put_new("view", "day")
      |> Map.put_new("spaces", "")

    key = {org, branch_id, selection}

    if a.reuse_background && a.background_key == key && a.branch && a.branch.id == branch_id &&
         !a.journal_operator && !a.windows_mode && !a.new_booking &&
         Ritmica.Organizations.journal_scope?(a.actor, org, a.branch) do
      assign(socket,
        params: params,
        scale: scale(params),
        calendar_data: SpaceCalendar.select_mobile(a.calendar_data, params["mobile_space"])
      )
    else
      load_period(socket, org, branch_id, params, selection)
    end
  end

  defp scale(params),
    do: if(params["scale"] in ~w(5 10 15), do: String.to_integer(params["scale"]), else: 15)

  defp load_period(socket, org, branch_id, params, selection) do
    previous = socket.assigns
    actor = socket.assigns.actor
    day = selected_day(params["day"], nil)

    pro_schedule = GroupNavigation.pro_schedule?(org)
    own_availability = pro_schedule && org.role == :performer

    params =
      if pro_schedule do
        params = Map.drop(params, ~w(mode return_view window_form))
        params = if own_availability, do: params, else: Map.delete(params, "window_service")

        if params["window"] == "1" && params["kind"] == "group",
          do: params |> Map.drop(~w(window kind)) |> Map.put("group_schedule", "1"),
          else: params
      else
        Map.delete(params, "scope")
      end

    personal_scope = pro_schedule && params["scope"] == "personal"

    params =
      if personal_scope && params["group_schedule"] == "1",
        do: Map.delete(params, "group_schedule"),
        else: params

    windows_mode = RitmicaWeb.JournalPaths.windows_enabled?() and params["mode"] == "windows"
    scope = {org.id, branch_id}
    editing_closure = pro_schedule && params["window"] == "1" && params["kind"] == "closed"

    socket =
      if (not windows_mode and not editing_closure) or scope != socket.assigns.window_scope,
        do:
          assign(socket,
            window_selection: [],
            window_selecting: false,
            split_series: false,
            window_scope: scope
          ),
        else: socket

    filter_params =
      if windows_mode,
        do: Map.drop(params, ~w(service status statuses payment_status)),
        else: params

    selected = selected_statuses(filter_params)
    scale = scale(params)

    socket =
      assign(socket,
        organization: org,
        branches: [],
        branch: nil,
        journal_preferences: nil,
        journal_operator: nil,
        journal_page: nil,
        journal_spaces: [],
        selected_spaces: [],
        window_forms: [],
        manual_windows: [],
        window_slots: [],
        session_drawer: nil,
        visit_drawer: nil,
        new_booking: nil,
        day: day,
        today: nil,
        selected_statuses: selected,
        scale: scale,
        view: "day",
        rows: [],
        group_rows: [],
        reservation_rows: [],
        performers: [],
        services: [],
        calendar_data: nil,
        feed_url:
          if(socket.assigns.organization && socket.assigns.organization.id == org.id,
            do: socket.assigns.feed_url
          ),
        feed_notice:
          if(socket.assigns.organization && socket.assigns.organization.id == org.id,
            do: socket.assigns.feed_notice
          )
      )

    # Parse the payment value here. Visits checks the block and the effective grant under lock.
    with {:ok, filters} <- journal_filters(filter_params, true),
         filters = if(personal_scope, do: Map.put(filters, :personal_only, true), else: filters),
         staff = filters[:performer_ids] || List.wrap(filters[:performer_id]),
         requested =
           staff_view(
             staff,
             if(windows_mode and params["view"] == "list", do: "day", else: params["view"])
           ),
         {:ok, period} <-
           Ritmica.Organizations.journal_period(
             actor,
             org.id,
             branch_id,
             day,
             @views[requested],
             %{
               occupancy: previous[:occupancy],
               filters: filters,
               statuses: selected,
               windows: windows_mode,
               spaces: !windows_mode and params["grouping"] == "spaces",
               space_ids:
                 if(!windows_mode and is_binary(params["spaces"]),
                   do: String.split(params["spaces"], ","),
                   else: []
                 ),
               page: params["journal_page"],
               sort:
                 if(params["journal_sort"] in ["date", "service"],
                   do: params["journal_sort"],
                   else: ""
                 )
             }
           ),
         period = complete_period(period, previous),
         branch = period.branch,
         day = day || period.today,
         space_state = Map.put(period.space_state, :mobile, params["mobile_space"]),
         params = Map.put(params, "spaces", Enum.join(space_state.selected, ",")),
         view = to_string(period.view),
         first = period.first,
         performers = period.performers,
         services = period.services,
         services =
           if(personal_scope,
             do: Enum.reject(services, &(&1.service_type == "group")),
             else: services
           ),
         {:ok, window_services} <- window_services(params["window_service"], services),
         params =
           if(window_services == [],
             do: Map.delete(params, "window_service"),
             else: Map.put(params, "window_service", Enum.join(window_services, ","))
           ),
         rows = period.rows,
         reservations = period.reservations,
         group_rows = period.groups ++ if(space_state.mode, do: period.personal, else: []),
         personal_windows = if(space_state.mode, do: [], else: period.personal),
         {:ok, calendar} <-
           JournalCalendarData.build(
             period.calendar,
             org,
             branch,
             first,
             view,
             Map.merge(filters, %{windows_mode: windows_mode, spaces_mode: space_state.mode}),
             %{
               rows: rows,
               groups: group_rows,
               reservations: reservations,
               personal_windows: personal_windows
             }
           ) do
      people = Enum.filter(performers, &(&1.active and (staff == [] or &1.id in staff)))
      dates = Date.range(first, Date.add(first, period_size(view) - 1))

      manual = if windows_mode or pro_schedule, do: period.manual, else: []

      {:ok, forms} =
        if windows_mode,
          do: Ritmica.Publication.Journal.window_forms(actor, org.id, branch.id),
          else: {:ok, []}

      manual =
        Enum.filter(manual, fn w ->
          if pro_schedule do
            w.kind == :closed
          else
            window_services == [] or is_nil(w.service_ids) or
              Enum.any?(w.service_ids, &(&1 in window_services))
          end
        end)

      slots =
        if windows_mode or own_availability,
          do: window_slots(actor, org, branch, people, dates, window_services, params),
          else: []

      calendar =
        JournalCalendarData.with_windows(calendar, branch, slots, %{
          manual: manual,
          services: services,
          pro_schedule: pro_schedule,
          windows_mode: windows_mode,
          params: params
        })

      assign(socket,
        background_key: {org, branch_id, Map.put(selection, "day", Date.to_iso8601(day))},
        journal_page: period.pagination,
        filters: Map.put(filters, :spaces_mode, space_state.mode),
        journal_spaces: Enum.reject(space_state.spaces, & &1.archived_at),
        selected_spaces: space_state.selected,
        windows_mode: windows_mode,
        params: params,
        window_service_ids: window_services,
        window_forms: forms,
        manual_windows: manual,
        window_slots: slots,
        window_reason: nil,
        period_start: first,
        view: view,
        rows: rows,
        group_rows: group_rows,
        reservation_rows: reservations,
        performers: performers,
        services: services,
        setup_action: period.setup,
        branch: branch,
        branches: period.branches,
        today: period.today,
        day: day,
        journal_preferences: period.panel,
        journal_operator: period.operator_visit,
        calendar_data:
          SpaceCalendar.project(
            calendar,
            space_state,
            branch
          ),
        feed_active?: org.role == :performer && CalendarFeed.active?(actor, org.id) == {:ok, true}
      )
    else
      {:error, :changed} ->
        assign(socket, error: :changed)

      {:error, :staff_profile_required} ->
        assign(socket, filters: %{}, error: :staff_profile_required)

      {:error, :forbidden} ->
        assign(socket, filters: %{}, error: :access)

      {:error, :invalid_filters} ->
        with {:ok, branches} <- Ritmica.Organizations.list_branches(actor, org.id),
             %{} = branch <- Enum.find(branches, &(&1.id == branch_id)) do
          today = DateTime.to_date(DateTime.now!(branch.time_zone))

          assign(socket,
            filters: %{},
            error: :filters,
            branch: branch,
            branches: branches,
            day: day || today,
            today: today
          )
        else
          _ -> assign(socket, filters: %{}, error: :access)
        end

      _ ->
        assign(socket, filters: %{}, error: :read)
    end
  end

  defp complete_period(period, %{occupancy: {_, _}} = previous) do
    Map.merge(period, %{
      branch: %{period.branch | active_space_count: previous.branch.active_space_count},
      branches: previous.branches,
      services: previous.services,
      panel: previous.journal_preferences,
      operator_visit: previous.journal_operator,
      setup: previous.setup_action,
      space_state: %{period.space_state | spaces: previous.journal_spaces}
    })
  end

  defp complete_period(period, _), do: period

  defp window_services(raw, _) when raw in [nil, ""], do: {:ok, []}

  defp window_services(raw, services) when is_binary(raw) do
    ids = MapSet.new(String.split(raw, ","))
    selected = for s <- services, s.service_type != "group", to_string(s.id) in ids, do: s.id
    if Enum.all?(ids, &id_param_value/1), do: {:ok, selected}, else: {:error, :invalid_filters}
  end

  defp window_services(_, _), do: {:error, :invalid_filters}

  defp window_slots(actor, org, branch, people, dates, services, params) do
    form = id_param_value(params["window_form"])

    service = if services != [], do: services

    with true <- not is_nil(service) or not is_nil(form),
         {:ok, slots} <-
           Ritmica.Publication.Journal.window_slots(
             actor,
             org.id,
             branch.id,
             service,
             Enum.map(people, & &1.id),
             dates,
             form
           ) do
      slots
    else
      _ -> []
    end
  end
end

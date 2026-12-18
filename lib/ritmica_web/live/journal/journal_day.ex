defmodule RitmicaWeb.WorkplaceLive.JournalDay do
  @moduledoc false
  import Phoenix.Component
  alias Ritmica.CalendarFeed
  alias Ritmica.Catalog
  alias Ritmica.Scheduling.Calendar, as: ScheduleCalendar
  alias RitmicaWeb.GroupsLive
  alias RitmicaWeb.JournalCalendarData
  alias RitmicaWeb.SpaceCalendar
  import RitmicaWeb.WorkplaceLive.JournalFilters
  import RitmicaWeb.JournalComponents

  @views %{"day" => :day, "week" => :week, "list" => :list}
  def load_journal(socket, org, branches, branch, params) do
    actor = socket.assigns.actor
    today = branch.time_zone |> DateTime.now!() |> DateTime.to_date()
    day = selected_day(params["day"], today)

    pro_schedule = GroupsLive.pro_schedule?(org)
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
    scope = {org.id, branch.id}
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
    scale = if params["scale"] in ~w(5 10 15), do: String.to_integer(params["scale"]), else: 15
    payments? = Ritmica.Scheduling.payment_filter_available?(actor, org.id)

    socket =
      assign(socket,
        organization: org,
        branches: branches,
        branch: branch,
        day: day,
        today: today,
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

    with {:ok, filters} <- journal_filters(filter_params, payments?),
         filters = if(personal_scope, do: Map.put(filters, :personal_only, true), else: filters),
         {:ok, space_state} <- SpaceCalendar.load(actor, org, branch, day, params, windows_mode),
         params = Map.put(params, "spaces", Enum.join(space_state.selected, ",")),
         staff = filters[:performer_ids] || List.wrap(filters[:performer_id]),
         view =
           if(org.role == :performer || space_state.mode,
             do: "day",
             else:
               staff_view(
                 staff,
                 if(windows_mode and params["view"] == "list", do: "day", else: params["view"])
               )
           ),
         first = period_start(view, day),
         {:ok, performers} <- journal_performers(actor, org, branch),
         {:ok, services} <- journal_services(actor, org, branch),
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
         {:ok, rows} <-
           Ritmica.Scheduling.journal(actor, org.id, branch.id, first, @views[view], filters),
         {:ok, group_rows} <- journal_groups(actor, org, branch, first, view, filters),
         {:ok, reservations} <-
           Ritmica.Bookings.reservations(
             actor,
             org.id,
             branch.id,
             first,
             period_size(view),
             filters
           ),
         reservations = if(:confirmed in selected, do: reservations, else: []),
         rows = Enum.filter(rows, &(row_status(&1.booking) in selected)),
         group_rows =
           group_rows
           |> Enum.filter(
             &(&1.series_kind == :group && !&1.session.cancelled_at &&
                 JournalCalendarData.group_display_status(&1.session) in selected)
           ),
         {:ok, personal_windows} <-
           journal_personal_windows(
             actor,
             org,
             branch,
             first,
             view,
             filters,
             windows_mode,
             space_state.mode
           ),
         rows = SpaceCalendar.filter(rows, space_state),
         reservations = SpaceCalendar.filter(reservations, space_state),
         personal_windows =
           if(:confirmed in selected,
             do: SpaceCalendar.filter(personal_windows, space_state),
             else: []
           ),
         group_rows =
           SpaceCalendar.filter(group_rows, space_state) ++
             if(space_state.mode, do: personal_windows, else: []),
         personal_windows = if(space_state.mode, do: [], else: personal_windows),
         {:ok, calendar} <-
           JournalCalendarData.build(
             actor,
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

      {:ok, manual} =
        if windows_mode or pro_schedule,
          do:
            Ritmica.Scheduling.windows(
              actor,
              org.id,
              branch.id,
              dates,
              Enum.map(people, & &1.id)
            ),
          else: {:ok, []}

      {:ok, forms} =
        if windows_mode,
          do: Ritmica.Scheduling.window_forms(actor, org.id, branch.id),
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
        setup_action: setup_action(actor, org),
        calendar_data:
          SpaceCalendar.project(
            calendar,
            space_state,
            branch
          ),
        feed_active?: org.role == :performer && CalendarFeed.active?(actor, org.id) == {:ok, true}
      )
    else
      {:error, :staff_profile_required} ->
        assign(socket, filters: %{}, error: :staff_profile_required)

      {:error, :forbidden} ->
        assign(socket, filters: %{}, error: :access)

      {:error, :invalid_filters} ->
        assign(socket, filters: %{}, error: :filters)

      _ ->
        assign(socket, filters: %{}, error: :read)
    end
  end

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
           Ritmica.Scheduling.window_slots(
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

  defp setup_action(actor, %{id: id, role: :owner, managed_schedule: true}) do
    case Ritmica.Organizations.setup_progress(actor, id) do
      {:ok, %{next: action}} -> action
      _ -> nil
    end
  end

  defp setup_action(_, _), do: nil

  defp journal_services(actor, org, branch) do
    if Ritmica.Permissions.available?(org, :catalog),
      do: Catalog.branch_services(actor, org.id, branch.id),
      else: Ritmica.Scheduling.journal_services(actor, org.id, branch.id)
  end

  defp journal_performers(actor, %{role: :performer} = org, branch),
    do: Ritmica.Scheduling.journal_performers(actor, org.id, branch.id)

  defp journal_performers(actor, org, branch),
    do: Ritmica.Scheduling.journal_performers(actor, org.id, branch.id, :history)

  defp journal_groups(actor, org, branch, day, view, filters) do
    if !Map.has_key?(filters, :status) && !Map.has_key?(filters, :payment_status) do
      session_filters = Map.take(filters, [:performer_id, :performer_ids, :service_id])

      kinds =
        for {kind, enabled} <- [
              {:group, GroupsLive.enabled?(org) && !filters[:personal_only]}
            ],
            enabled,
            do: kind

      Enum.reduce_while(kinds, {:ok, []}, fn kind, {:ok, rows} ->
        case Ritmica.Scheduling.journal_sessions(
               actor,
               org.id,
               branch.id,
               day,
               @views[view],
               Map.put(session_filters, :series_kind, kind)
             ) do
          {:ok, entries} -> {:cont, {:ok, rows ++ entries}}
          error -> {:halt, error}
        end
      end)
    else
      {:ok, []}
    end
  end

  defp journal_personal_windows(actor, org, branch, day, view, filters, windows_mode, spaces_mode) do
    if org.role in [:owner, :admin] && GroupsLive.personal?(org) &&
         (spaces_mode || Ritmica.Permissions.available?(org, :book)) && view != "list" &&
         !windows_mode do
      params =
        filters
        |> Map.take([:performer_id, :performer_ids, :service_id])
        |> Map.merge(
          if spaces_mode,
            do: %{series_kind: :personal},
            else: %{series_kind: :personal, exclude_closing: true}
        )

      now = DateTime.utc_now()

      with {:ok, rows} <-
             Ritmica.Scheduling.journal_sessions(
               actor,
               org.id,
               branch.id,
               day,
               @views[view],
               params
             ) do
        {:ok,
         Enum.filter(
           rows,
           &(&1.remaining == 1 && !&1.session.cancelled_at &&
               (spaces_mode ||
                  (is_nil(&1.session.attendance_closed_at) &&
                     ScheduleCalendar.in_booking_window?(&1.session.starts_at, branch, now))))
         )}
      end
    else
      {:ok, []}
    end
  end
end

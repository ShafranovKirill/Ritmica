defmodule RitmicaWeb.GroupsLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.GroupNavigation
  import RitmicaWeb.AdminFields, only: [id: 1]
  import __MODULE__.Workspace, only: [parse_day: 1, local: 3]

  alias RitmicaWeb.JournalPanels
  alias RitmicaWeb.OperationsLive.CustomerCard
  alias __MODULE__.{SeriesDates, SessionCard, TrainerReplacement, WeeklyList, Workspace}

  defp series_section_path(data, id, params, section) do
    extras = Map.take(params, ~w(replace_session series_filter dates_sort dates_page))
    series_path(data, id, Map.put(extras, "series_section", section))
  end

  defp series_sections(data, series, editor) do
    append_only? = series.details.editable_ids == [] && !choose_date?(series.details)
    edit_label = if append_only?, do: gettext("Добавить даты"), else: gettext("Изменить серию")

    [{"dates", gettext("Занятия")}] ++
      if(Ritmica.Permissions.available?(data.org, :notes),
        do: [{"notes", gettext("Заметки")}],
        else: []
      ) ++
      if(Ritmica.Permissions.available?(data.org, :manage),
        do: [{"history", gettext("История изменений")}],
        else: []
      ) ++
      if(can_schedule?(data.org, data.kind),
        do: [{"settings", edit_label}],
        else: []
      ) ++
      if(
        can_schedule?(data.org, data.kind) && length(data.spaces) > 1 &&
          Enum.any?(series.details.dates, &Workspace.upcoming?(&1.session)),
        do: [{"spaces", gettext("Изменить пространства")}],
        else: []
      ) ++
      if(
        (can_schedule?(data.org, data.kind) && !append_only? &&
           series.details.protection != :series_public_booking_protected) ||
          (data.kind == :group && editor && !pro_schedule?(data.org)),
        do: [{"add", gettext("Добавить даты")}],
        else: []
      ) ++
      if(
        data.kind == :group && editor &&
          Enum.any?(series.details.dates, &Workspace.upcoming?(&1.session)),
        do: [{"replace", gettext("Заменить исполнителя")}],
        else: []
      )
  end

  defp series_section(params, sections) do
    requested =
      params["series_section"] ||
        cond do
          params["replace_session"] -> "replace"
          params["schedule"] == "edit" -> "settings"
          true -> "dates"
        end

    if List.keymember?(sections, requested, 0), do: requested, else: "dates"
  end

  defp series_trigger(data, id), do: "#{data.kind}-series-open-#{id}"

  defp choose_date?(%{editable_ids: [], protection: :series_public_booking_protected}), do: true
  defp choose_date?(_), do: false

  defp edit_source(%{editable_ids: ids} = details) when is_list(ids) do
    selected = MapSet.new(ids)
    {dates, kept} = Enum.split_with(details.dates, &MapSet.member?(selected, &1.session.id))

    %{details | dates: dates, breaks: []}
    |> Map.put(:kept_count, length(kept))
    |> Map.put(:kept_times, Enum.map(kept, & &1.session.starts_at))
    |> Map.put(:template, if(dates == [], do: series_template(details)))
  end

  defp edit_source(details), do: details

  defp series_template(details) do
    regular = MapSet.new(details.regular_ids)
    newest = Enum.reverse(details.dates)
    Enum.find(newest, List.first(newest), &MapSet.member?(regular, &1.session.id))
  end

  defp series_summary(details, branch) do
    rows = details.dates

    days =
      Enum.map(rows, &Ritmica.Organizations.BranchTime.local_date(&1.session.starts_at, branch))

    weekdays = days |> Enum.map(&Date.day_of_week/1) |> Enum.uniq() |> Enum.sort()
    weekday_names = ~w(Пн Вт Ср Чт Пт Сб Вс)

    %{
      period:
        days
        |> Enum.uniq()
        |> then(&[List.first(&1), List.last(&1)])
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> Enum.map_join(" – ", &Calendar.strftime(&1, "%d.%m.%Y")),
      weekdays:
        if(length(weekdays) == 7,
          do: gettext("Ежедневно"),
          else: Enum.map_join(weekdays, ", ", &Enum.at(weekday_names, &1 - 1))
        ),
      times:
        rows
        |> Enum.map(
          &"#{local(&1.session.starts_at, branch, "%H:%M")}–#{local(&1.session.ends_at, branch, "%H:%M")}"
        )
        |> Enum.uniq()
        |> summarize_values(),
      staff:
        rows
        |> Enum.map(& &1.trainer)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> summarize_values(),
      rooms:
        rows
        |> Enum.map(& &1.session.room)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> summarize_values(),
      capacity:
        rows
        |> Enum.map(& &1.session.capacity)
        |> Enum.uniq()
        |> Enum.sort()
        |> summarize_capacity()
    }
  end

  defp summarize_values([]), do: nil
  defp summarize_values(values) when length(values) <= 3, do: Enum.join(values, ", ")

  defp summarize_values(values),
    do: Enum.join(Enum.take(values, 3), ", ") <> " +#{length(values) - 3}"

  defp summarize_capacity([]), do: nil
  defp summarize_capacity([count]), do: to_string(count)
  defp summarize_capacity(counts), do: "#{List.first(counts)}–#{List.last(counts)}"

  defp session_return(data, %{"from" => "day-overview"}) do
    RitmicaWeb.DayOverviewNavigation.path(data.org.id, data.branch.id)
  end

  defp session_return(data, params) do
    if params["from"] == "journal" or not manager?(data.org), do: journal_path(data, params)
  end

  defp session_close_path(%{kind: :personal} = data, params) do
    query = %{"day" => data.day}

    if params["series_dialog"] in ["edit", "dates"] do
      action =
        if params["series_dialog"] == "edit" && can_schedule?(data.org, :personal),
          do: "edit",
          else: "dates"

      query = Map.merge(query, %{"schedule" => action, "source" => data.details.series.id})

      schedule_path(
        data,
        if(action == "edit", do: Map.put(query, "show_dates", "1"), else: query)
      )
    else
      schedule_path(data, query)
    end
  end

  defp session_close_path(data, params) do
    focus =
      if params["series_dialog"] == "group",
        do: %{"focus_session" => data.details.session.id},
        else: %{}

    series_path(data, data.details.series.id, focus)
  end

  attr(:data, :map, required: true)
  attr(:source, :map, required: true)
  attr(:dialog, :string, required: true)

  defp personal_schedule_dates(assigns) do
    ~H"""
    <ul class="personal-schedule-dates" role="list" aria-label={gettext("Занятия серии")}>
      <li :for={row <- @source.dates} class="personal-schedule-date">
        <div>
          <time datetime={DateTime.to_iso8601(row.session.starts_at)}>{local(row.session.starts_at, @data.branch, "%d.%m.%Y")}</time>
          <small class="work-hint">{local(row.session.starts_at, @data.branch, "%H:%M")}–{local(row.session.ends_at, @data.branch, "%H:%M")}</small>
        </div>
        <div>
          <span>{row.trainer}</span>
          <small :if={length(@data.spaces) > 1 && row.session.room} class="work-hint">{row.session.room}</small>
        </div>
        <div>
          <span :if={row[:guest]}>{row.guest.name}</span>
          <span :if={!row[:guest] && !row.session.cancelled_at} class="personal-schedule-available">{gettext("Свободно")}</span>
          <SaladUI.Badge.badge :if={row.session.cancelled_at} class="work-badge" data-status="cancelled">{gettext("Отменено")}</SaladUI.Badge.badge>
        </div>
        <RitmicaWeb.WorkplaceControls.action_link id={"group-session-#{row.session.id}"} variant="outline"
          patch={RitmicaWeb.DrawerPaths.path(
            drawer_base(@data, %{"schedule" => @dialog, "source" => @source.series.id, "show_dates" => "1"}),
            :personal, row.session.id)}>
          {gettext("Открыть занятие")}
        </RitmicaWeb.WorkplaceControls.action_link>
      </li>
    </ul>
    """
  end

  attr(:sheet, :boolean, required: true)
  attr(:session, :boolean, default: false)
  attr(:focus, :string, default: nil)
  slot(:inner_block, required: true)

  defp group_frame(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.dialog :if={@sheet} id="group-sheet" class={["work-sheet", @session && "group-session-modal"]} open phx-hook="GroupSheet"
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
      data-return-focus={@focus} aria-labelledby="group-title">
      <div class="work-sheet-body admin-stack">{render_slot(@inner_block)}</div>
    </RitmicaWeb.WorkplaceControls.dialog>
    <div :if={!@sheet} class="admin-stack">{render_slot(@inner_block)}</div>
    """
  end

  defp focus_after_close(%{page: :create}, _), do: "group-create"

  defp focus_after_close(%{page: :session, kind: :personal} = data, params)
       when not is_map_key(params, "series_dialog") and not is_map_key(params, "from") do
    action = if can_schedule?(data.org, :personal), do: "edit", else: "dates"
    "personal-#{action}-#{data.details.series.id}"
  end

  defp focus_after_close(%{page: :session, details: details}, _),
    do: "group-session-#{details.session.id}"

  defp focus_after_close(_, _), do: nil

  defp schedule_title("copy", :personal), do: gettext("Скопировать персональное расписание")
  defp schedule_title("edit", :personal), do: gettext("Редактировать персональное расписание")
  defp schedule_title(_, :personal), do: gettext("Создать персональное расписание")

  defp schedule_title("copy", _), do: gettext("Скопировать групповое расписание")
  defp schedule_title("edit", _), do: gettext("Редактировать групповое расписание")
  defp schedule_title(_, _), do: gettext("Создать групповое расписание")

  defp protected_schedule_text(:series_public_booking_protected),
    do:
      gettext(
        "В расписании есть занятия со скрытой записью или записью по телефону. Управляйте их доступностью в карточках занятий."
      )

  defp protected_schedule_text(_),
    do:
      gettext(
        "В расписании есть прошедшие занятия, записи клиентов или история. Откройте расписание, чтобы управлять отдельными датами."
      )

  @impl true
  def mount(_, session, socket) do
    peer = if connected?(socket), do: get_connect_info(socket, :peer_data)

    {:ok,
     assign(socket,
       browser: session["workplace_browser"],
       ip: peer && peer.address,
       data: nil,
       params: %{},
       schedule_filters: %{},
       notice: nil,
       next_notice: nil,
       revision: 0
     )}
  end

  @impl true
  def handle_params(params, uri, socket) do
    scope = {socket.assigns.actor, params["org"], params["branch"]}

    filters =
      case params["filters"] do
        proof when is_binary(proof) and byte_size(proof) < 1024 ->
          case RitmicaWeb.NavigationProof.open_filters(proof) do
            {:ok, {^scope, values}} -> values
            _ -> %{}
          end

        _ ->
          %{}
      end

    socket =
      socket
      |> JournalPanels.prepare(params, uri)
      |> assign(
        params: params,
        schedule_filters: filters,
        notice: socket.assigns.next_notice,
        next_notice: nil,
        revision: socket.assigns.revision + 1,
        schedule_key: Ritmica.Workplace.random_token()
      )
      |> refresh()

    case socket.assigns.data do
      %{page: :create} = data ->
        cond do
          can_create_schedule?(data.org, data.kind) ->
            date = parse_day(params["day"]) || data.today

            {:noreply,
             push_patch(socket,
               to: schedule_path(data, %{"day" => date, "schedule" => "1"}),
               replace: true
             )}

          !pro_schedule?(data.org) && RitmicaWeb.JournalPaths.windows_enabled?() ->
            {:noreply, push_navigate(socket, to: windows_path(data), replace: true)}

          true ->
            {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  defp refresh(socket) do
    socket = Workspace.refresh(socket)
    a = socket.assigns

    customer =
      with %{page: :list} = data <- a.data,
           {:ok, customer} <-
             CustomerCard.load_overlay(a.actor, data, a.card_params, a.visit_trail) do
        customer
      else
        _ -> nil
      end

    staff =
      with nil <- customer,
           %{page: :list, trainers: trainers} = data <- a.data,
           staff_id when is_integer(staff_id) <- id(a.params["staff"]),
           true <- Enum.any?(trainers, &(&1.id == staff_id)),
           {:ok, profile} <-
             Ritmica.StaffDirectoryProfile.get(
               a.actor,
               data.org.id,
               data.branch.id,
               {:performer, staff_id}
             ) do
        %{profile: profile, week: staff_week(a.actor, data, staff_id)}
      else
        _ -> nil
      end

    assign(socket, customer: customer, staff_card: staff)
  end

  defp staff_week(actor, data, staff_id) do
    params = %{
      "org" => to_string(data.org.id),
      "branch" => to_string(data.branch.id),
      "staff" => to_string(staff_id),
      "view" => "week",
      "date" => Date.to_iso8601(data.day)
    }

    with true <- Ritmica.Permissions.available?(data.org, :schedule),
         {:ok, week} <- RitmicaWeb.WorkScheduleLive.ScheduleData.load(actor, params, ""),
         true <- Enum.any?(week.performers, &(&1.id == staff_id)) do
      for day <- week.days do
        intervals = week.cells[{staff_id, day}].intervals

        {day,
         Enum.map_join(
           intervals,
           ", ",
           &RitmicaWeb.WorkScheduleActivities.interval_label(&1, data.branch)
         )}
      end
    else
      _ -> nil
    end
  end

  defp customer_base(data, params) do
    extras =
      Map.take(
        params,
        ~w(series series_filter dates_sort dates_page focus_session origin_series record record_kind record_tab record_focus parent_session parent_kind parent_focus people_page people_sort)
      )

    schedule_path(data, Map.put(extras, "day", data.day))
  end

  defp customer_route(data, params, card) when map_size(card) > 0,
    do: JournalPanels.customer(customer_base(data, params), card)

  defp customer_route(data, _, _), do: drawer_base(data, %{})

  defp customer_back(data, params) do
    cond do
      params["record_kind"] == "visit" -> {customer_base(data, params), gettext("Назад к визиту")}
      params["record"] -> {customer_base(data, params), gettext("Назад к занятию")}
      params["series"] -> {customer_base(data, params), gettext("Назад к серии")}
      true -> nil
    end
  end

  @impl true
  def handle_info({:customer_saved, editor, client}, socket) do
    case socket.assigns do
      %{editor_id: ^editor, customer: %{client: %{id: ^client}}} = a ->
        target =
          customer_route(a.data, a.params, Map.take(a.card_params, ~w(client client_branch)))

        {:noreply, push_patch(socket, to: target, replace: true)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_info({:empty_registry, %{"before" => before}, to}, socket) do
    if socket.assigns.card_params["before"] == to_string(before),
      do: {:noreply, push_patch(socket, to: to, replace: true)},
      else: {:noreply, socket}
  end

  def handle_info(
        {:group_schedule_updated, series, _day, _count},
        %{assigns: %{data: %{group_series: %{details: %{series: %{id: series}}}} = data}} = socket
      ) do
    {:noreply,
     socket
     |> assign(next_notice: gettext("Расписание обновлено."))
     |> push_patch(to: series_path(data, series), replace: true)}
  end

  def handle_info(
        {event, series, day, _count},
        %{assigns: %{data: %{page: :list} = data, params: %{"schedule" => action}}} = socket
      )
      when event in [:group_schedule_created, :group_schedule_updated] and
             action in ["1", "copy", "edit"] do
    {:noreply,
     socket
     |> assign(
       next_notice:
         if(event == :group_schedule_updated,
           do: gettext("Расписание обновлено."),
           else: gettext("Расписание создано.")
         )
     )
     |> push_patch(
       to: series_path(data, series, %{"day" => day}),
       replace: true
     )}
  end

  def handle_info({event, _, _, _}, socket)
      when event in [:group_schedule_created, :group_schedule_updated],
      do: {:noreply, socket}

  def handle_info(event, socket)
      when event in [:workplace_access_changed, :visit_changed, :schedule_record_changed] do
    {:noreply, socket |> update(:revision, &(&1 + 1)) |> refresh()}
  end

  def handle_info({:visit_comment_undo_expired, booking_id, token}, socket) do
    if id(socket.assigns.params["record"]) == booking_id do
      send_update(RitmicaWeb.VisitComment, id: "comment-editor-#{booking_id}", expire_undo: token)
    end

    {:noreply, socket}
  end

  def handle_info({:journal_saved, id}, %{assigns: %{data: data, params: params}} = socket)
      when not is_nil(data) do
    base = drawer_base(data, params)

    to =
      if id,
        do:
          RitmicaWeb.DrawerPaths.path(
            base,
            :visit,
            id,
            RitmicaWeb.DrawerPaths.visit_context(params)
          ),
        else: RitmicaWeb.DrawerPaths.visit_return(base, params)

    {:noreply, push_patch(socket, to: to, replace: true)}
  end

  def handle_info({:journal_editor_closed, _}, %{assigns: %{data: data, params: params}} = socket)
      when not is_nil(data),
      do:
        {:noreply,
         push_patch(socket,
           to: RitmicaWeb.DrawerPaths.visit_return(drawer_base(data, params), params),
           replace: true
         )}

  def handle_info(
        {:group_dates_saved, revision, series, notice},
        %{assigns: %{data: data, revision: revision}} = socket
      )
      when not is_nil(data) do
    {:noreply,
     socket
     |> assign(next_notice: notice)
     |> push_patch(
       to: series_path(data, series),
       replace: true
     )}
  end

  def handle_info({:group_dates_saved, _, _, _}, socket), do: {:noreply, socket}

  def handle_info(
        {:group_trainer_replaced, revision},
        %{assigns: %{revision: revision}} = socket
      ),
      do: {:noreply, refresh(socket)}

  def handle_info({:group_trainer_replaced, _}, socket), do: {:noreply, socket}

  @impl true
  def handle_event(event, params, %{assigns: %{customer: %{client: _}}} = socket)
      when event in ["classify-customer", "save-consent"] do
    CustomerCard.submit(socket, event, params, &refresh/1)
  end

  def handle_event(event, params, socket) do
    socket = refresh(socket)

    if socket.assigns.data,
      do: {:noreply, command(event, params, socket)},
      else: {:noreply, socket}
  rescue
    DBConnection.ConnectionError ->
      {:noreply,
       assign(socket, notice: gettext("Связь с сервером прервалась. Повторите действие."))}
  end

  defp command(
         "delete-schedule",
         %{"revision" => revision},
         %{assigns: %{params: %{"delete" => raw}, data: %{schedule_source: source} = data}} =
           socket
       ) do
    with %{series: %{id: series}} <- source,
         true <- id(raw) == series and can_schedule?(data.org, data.kind),
         {:ok, _} <-
           Ritmica.Scheduling.delete_group(
             socket.assigns.actor,
             data.org.id,
             data.branch.id,
             series,
             revision,
             socket.assigns.schedule_key,
             data.kind
           ) do
      socket
      |> assign(next_notice: gettext("Расписание удалено."))
      |> push_patch(to: schedule_path(data, %{"day" => data.day}), replace: true)
    else
      {:error, protection}
      when protection in [:series_protected, :series_public_booking_protected] ->
        socket |> refresh() |> assign(notice: protected_schedule_text(protection))

      {:error, reason} ->
        socket
        |> refresh()
        |> assign(notice: __MODULE__.Workspace.error_text(reason, data.branch))

      _ ->
        socket
    end
  end

  defp command(
         "weekly-order",
         %{"sort" => sort},
         %{assigns: %{data: %{page: :list} = data}} = socket
       )
       when sort in ["", "name", "date"] do
    push_patch(socket,
      to:
        path(
          data.org.id,
          data.branch.id,
          Map.merge(Map.take(socket.assigns.params, ["filters"]), %{
            "day" => data.day,
            "sort" => sort
          })
        )
    )
  end

  defp command(
         "schedule-search",
         %{"search" => query},
         %{assigns: %{data: %{page: :list, schedule_filters: filters}}} = socket
       )
       when is_binary(query) do
    search = query |> String.trim() |> String.slice(0, 100)
    update_schedule_filters(socket, filters |> Map.delete(:customer) |> Map.put(:search, search))
  end

  defp command("schedule-filter", params, %{assigns: %{data: %{page: :list} = data}} = socket) do
    update_schedule_filters(socket, %{
      search:
        get_in(data, [:schedule_filters, :search]) || get_in(data, [:schedule_filters, :customer]),
      space_id: id(params["space_id"]),
      trainer_id: id(params["trainer_id"])
    })
  end

  defp command("period", params, %{assigns: %{data: %{page: :list} = data}} = socket) do
    branch = Enum.find(data.branches, &(&1.id == id(params["branch"]))) || data.branch

    push_patch(socket,
      to: path(data.org.id, branch.id, %{"day" => parse_day(params["day"]) || data.day})
    )
  end

  defp command(_, _, socket), do: socket

  defp update_schedule_filters(socket, filters) do
    filters = Map.reject(filters, fn {_, value} -> value in [nil, ""] end)
    %{actor: actor, data: data, params: current} = socket.assigns
    scope = {actor, current["org"], current["branch"]}
    query = Map.take(current, ~w(day sort))

    query =
      if map_size(filters) == 0,
        do: query,
        else:
          Map.put(
            query,
            "filters",
            RitmicaWeb.NavigationProof.seal_filters(scope, filters)
          )

    push_patch(socket, to: path(data.org.id, data.branch.id, query, data.kind), replace: true)
  end
end

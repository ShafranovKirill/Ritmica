defmodule RitmicaWeb.GroupsLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [id: 1]
  import __MODULE__.Workspace, only: [refresh: 1, parse_day: 1, local: 3]

  alias __MODULE__.{SeriesDates, SessionCard, TrainerReplacement, WeeklyList, Workspace}
  alias Ritmica.Scheduling.Groups

  @journal_params RitmicaWeb.JournalPaths.filter_keys()

  def enabled?(%{enabled_blocks: blocks} = org),
    do: :group_classes in blocks and Ritmica.Permissions.available?(org, :groups)

  def enabled?(_), do: false

  def manager?(%{role: role}), do: role in [:owner, :admin]
  def manager?(_), do: false

  def pro_schedule?(org), do: Ritmica.Scheduling.Windows.calculated?(org)

  def can_schedule?(org),
    do:
      pro_schedule?(org) && enabled?(org) &&
        Ritmica.Scheduling.Windows.can_place_groups?(org)

  def personal?(org),
    do: pro_schedule?(org) && Ritmica.Permissions.available?(org, :journal)

  def available?(org, :personal), do: personal?(org)
  def available?(org, :group), do: enabled?(org)

  def can_schedule?(org, :personal),
    do: personal?(org) && manager?(org) && Ritmica.Permissions.available?(org, :edit_schedule)

  def can_schedule?(org, :group), do: can_schedule?(org)

  def can_create_schedule?(org, kind), do: can_schedule?(org, kind)

  def path(org, branch, params \\ %{}, kind \\ :group) do
    suffix = if kind == :personal, do: "personal-schedule", else: "groups"
    base = "/admin/organizations/#{org}/branches/#{branch}/#{suffix}"
    if map_size(params) == 0, do: base, else: base <> "?" <> URI.encode_query(params)
  end

  def schedule_path(data, params \\ %{}),
    do: path(data.org.id, data.branch.id, schedule_params(data, params), data.kind)

  defp schedule_params(data, params) do
    Map.merge(Map.get(data, :schedule_context, %{}), with_page(data, params))
  end

  defp with_page(%{schedule_page: %{page: n}, day: day}, %{"day" => day} = params)
       when n > 1, do: Map.put_new(params, "schedule_page", n)

  defp with_page(_, params), do: params

  def drawer_base(data, params) do
    schedule_path(
      data,
      Map.merge(
        %{"day" => data.day},
        Map.take(
          params,
          ~w(series series_filter dates_sort dates_page schedule source focus_session show_dates)
        )
      )
    )
  end

  def series_path(data, id, params \\ %{}) do
    schedule_path(data, Map.merge(%{"day" => data.day, "series" => id}, params))
  end

  defp series_section_path(data, id, params, section) do
    extras = Map.take(params, ~w(replace_session series_filter dates_sort dates_page))
    series_path(data, id, Map.put(extras, "series_section", section))
  end

  defp series_sections(data, series, editor) do
    [{"dates", gettext("Занятия")}] ++
      if(Ritmica.Permissions.available?(data.org, :notes),
        do: [{"notes", gettext("Заметки")}],
        else: []
      ) ++
      if(Ritmica.Permissions.available?(data.org, :manage),
        do: [{"history", gettext("История изменений")}],
        else: []
      ) ++
      if(can_schedule?(data.org, data.kind) && !series.details.protected?,
        do: [{"settings", gettext("Редактировать")}],
        else: []
      ) ++
      if(
        can_schedule?(data.org, data.kind) &&
          Enum.any?(series.details.dates, &Workspace.upcoming?(&1.session)),
        do: [{"spaces", gettext("Изменить пространства")}],
        else: []
      ) ++
      if(data.kind == :group && editor, do: [{"add", gettext("Добавить даты")}], else: []) ++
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

  defp series_summary(details, branch) do
    rows = details.dates
    days = Enum.map(rows, &Ritmica.Scheduling.Calendar.local_date(&1.session.starts_at, branch))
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

  def windows_path(data) do
    params = %{"mode" => "windows", "window" => "1", "kind" => "group", "day" => data.day}

    params =
      case data do
        %{page: :series, details: %{series: s}} ->
          Map.merge(params, %{
            "group_service" => to_string(s.service_id),
            "group_series" => to_string(s.id)
          })

        _ ->
          params
      end

    RitmicaWeb.JournalPaths.journal_path(data.org.id, data.branch.id, params)
  end

  def session_path(org, branch, session, params \\ %{}, kind \\ :group),
    do: path(org, branch, Map.put(params, "session", session), kind)

  def session_path_for(data, session, params \\ %{}),
    do: session_path(data.org.id, data.branch.id, session, params, data.kind)

  def from_journal(org, branch, session, params, kind \\ :group),
    do:
      session_path(
        org,
        branch,
        session,
        Map.put(Map.take(params, @journal_params), "from", "journal"),
        kind
      )

  def journal_path(data, params) do
    "/admin/organizations/#{data.org.id}/branches/#{data.branch.id}/journal?" <>
      URI.encode_query(Map.take(params, @journal_params))
  end

  defp session_return(data, %{"from" => "day-overview"}) do
    RitmicaWeb.DayOverviewLive.path(data.org.id, data.branch.id)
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
          <small :if={row.session.room} class="work-hint">{row.session.room}</small>
        </div>
        <div>
          <span :if={row[:guest]}>{row.guest.name}</span>
          <span :if={!row[:guest] && !row.session.cancelled_at} class="personal-schedule-available">{gettext("Свободно")}</span>
          <SaladUI.Badge.badge :if={row.session.cancelled_at} class="work-badge" data-status="cancelled">{gettext("Отменено")}</SaladUI.Badge.badge>
        </div>
        <.link id={"group-session-#{row.session.id}"} class="work-button work-outline"
          patch={RitmicaWeb.ScheduleDrawer.path(
            drawer_base(@data, %{"schedule" => @dialog, "source" => @source.series.id, "show_dates" => "1"}),
            :personal, row.session.id)}>
          {gettext("Открыть занятие")}
        </.link>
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
  def handle_params(params, _, socket) do
    scope = {socket.assigns.actor, params["org"], params["branch"]}

    filters =
      case params["filters"] do
        proof when is_binary(proof) and byte_size(proof) < 1024 ->
          case Phoenix.Token.decrypt(RitmicaWeb.Endpoint, "schedule filters", proof,
                 max_age: 86400
               ) do
            {:ok, {^scope, values}} -> values
            _ -> %{}
          end

        _ ->
          %{}
      end

    socket =
      socket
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

  @impl true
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
          RitmicaWeb.ScheduleDrawer.path(
            base,
            :visit,
            id,
            RitmicaWeb.ScheduleDrawer.visit_context(params)
          ),
        else: RitmicaWeb.ScheduleDrawer.visit_return(base, params)

    {:noreply, push_patch(socket, to: to, replace: true)}
  end

  def handle_info({:journal_editor_closed, _}, %{assigns: %{data: data, params: params}} = socket)
      when not is_nil(data),
      do:
        {:noreply,
         push_patch(socket,
           to: RitmicaWeb.ScheduleDrawer.visit_return(drawer_base(data, params), params),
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
           Groups.delete(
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

  defp command("schedule-filter", params, %{assigns: %{data: %{page: :list}}} = socket) do
    customer =
      if is_binary(params["customer"]),
        do: params["customer"] |> String.trim() |> String.slice(0, 100)

    filters =
      %{
        customer: customer,
        space_id: id(params["space_id"]),
        trainer_id: id(params["trainer_id"])
      }
      |> Map.reject(fn {_, value} -> value in [nil, ""] end)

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
            Phoenix.Token.encrypt(RitmicaWeb.Endpoint, "schedule filters", {scope, filters})
          )

    push_patch(socket, to: path(data.org.id, data.branch.id, query, data.kind), replace: true)
  end

  defp command("period", params, %{assigns: %{data: %{page: :list} = data}} = socket) do
    branch = Enum.find(data.branches, &(&1.id == id(params["branch"]))) || data.branch

    push_patch(socket,
      to: path(data.org.id, branch.id, %{"day" => parse_day(params["day"]) || data.day})
    )
  end

  defp command(_, _, socket), do: socket
end

defmodule RitmicaWeb.WorkplaceLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.JournalPaths, only: [journal_path: 3, visit_path: 3]
  import RitmicaWeb.WorkplaceScope
  import RitmicaWeb.JournalComponents

  alias Ritmica.{CalendarFeed, Catalog, Organizations, Scheduling}
  alias Ritmica.Scheduling.{BookingReservations, Journal, Visit}
  alias Ritmica.Scheduling.Calendar, as: ScheduleCalendar

  alias RitmicaWeb.{
    GrowthLive,
    GroupsLive,
    JournalPaths,
    SpaceCalendar,
    OperationsLive,
    VisitSheet
  }

  @views %{"day" => :day, "week" => :week, "list" => :list}
  defp localized_payment_options(),
    do: [
      {"unpaid", gettext("К оплате")},
      {"pending", gettext("В обработке")},
      {"paid", gettext("Оплачено / покрыто")}
    ]

  defp localized_payment_filters(),
    do: Map.new(localized_payment_options(), fn {value, _} -> {value, String.to_atom(value)} end)

  @statuses ~w(waiting acknowledged arrived completed cancelled no_show payment_hold)a
  @journal_statuses @statuses ++ [:confirmed]
  @journal_params JournalPaths.filter_keys()
  @colors ~w(status service performer space)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Oban.Notifier.listen(:journal_schedule)

    {:ok,
     assign(socket,
       topic: nil,
       params: %{},
       organizations: [],
       organization: nil,
       branches: [],
       branch: nil,
       statuses: @journal_statuses,
       filters: %{},
       performers: [],
       services: [],
       windows_mode: false,
       window_selection: [],
       window_selecting: false,
       split_series: false,
       window_scope: nil,
       window_forms: [],
       manual_windows: [],
       window_slots: [],
       window_reason: nil,
       calendar_data: nil,
       feed_url: nil,
       feed_active?: false,
       feed_notice: nil,
       journal_result: nil,
       result_token: nil,
       pending_result: nil,
       new_booking: nil,
       rows: [],
       group_rows: [],
       session_drawer: nil,
       visit_drawer: nil,
       reservation_rows: [],
       day: nil,
       today: nil,
       view: "day",
       visit: nil,
       client_path: nil,
       client_return: nil,
       group_return: nil,
       conversion_return: nil,
       history: [],
       tab: "details",
       error: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do:
      {:noreply,
       socket
       |> assign(
         params: params,
         pending_result: nil
       )
       |> put_result(socket.assigns.pending_result)
       |> refresh()}

  @impl true
  def handle_event("journal-statuses", params, socket) do
    checked = List.wrap(params["statuses"])
    selected = Enum.filter(@journal_statuses, &(to_string(&1) in checked))

    encoded =
      case selected do
        [] -> "none"
        @journal_statuses -> nil
        statuses -> Enum.join(statuses, ",")
      end

    query =
      socket.assigns
      |> journal_params()
      |> Map.drop(["status", "statuses"])
      |> maybe_param("statuses", encoded)

    {:noreply,
     push_patch(socket,
       to: journal_path(socket.assigns.organization.id, socket.assigns.branch.id, query)
     )}
  end

  def handle_event(
        "journal-filters",
        params,
        %{assigns: %{branch: %{id: branch}, organization: org}} = socket
      ) do
    staff =
      params |> Map.get("staff", []) |> List.wrap() |> Enum.filter(&is_binary/1)

    view = staff_view(staff, params["view"])

    params = Map.merge(params, %{"staff" => Enum.join(staff, ","), "view" => view})

    {:noreply, push_patch(socket, to: journal_path(org.id, branch, params))}
  end

  def handle_event("mobile-space", %{"mobile_space" => id}, socket) do
    a = socket.assigns
    params = Map.put(journal_params(a), "mobile_space", id)
    {:noreply, push_patch(socket, to: journal_path(a.organization.id, a.branch.id, params))}
  end

  def handle_event("window-select", _, socket) do
    {:noreply,
     assign(socket,
       window_selecting: !socket.assigns.window_selecting,
       window_selection: [],
       split_series: false
     )}
  end

  def handle_event("window-existing", %{"id" => raw} = params, socket) do
    a = socket.assigns

    with {:ok, id} <- id_param(raw), %{} = row <- Enum.find(a.manual_windows, &(&1.id == id)) do
      rows =
        if params["scope"] == "following",
          do:
            Ritmica.Scheduling.Windows.following(a.actor, a.organization.id, a.branch.id, row.id),
          else: {:ok, [row]}

      case rows do
        {:ok, rows} ->
          entries =
            Enum.map(rows, fn w ->
              %{
                person: w.performer_id,
                starts:
                  local(w.session_start || w.starts_at, a.branch.time_zone, "%Y-%m-%dT%H:%M:%S"),
                finish: local(w.ends_at, a.branch.time_zone, "%Y-%m-%dT%H:%M:%S"),
                source_id: w.id,
                source_revision: w.revision,
                kind: w.kind,
                services: w.service_ids || []
              }
            end)

          if a.window_selecting and params["scope"] != "following" do
            {:noreply, toggle_window(socket, hd(entries))}
          else
            {:noreply,
             socket
             |> assign(window_selection: entries, split_series: params["scope"] == "following")
             |> open_window_editor()}
          end

        _ ->
          {:noreply, refresh(socket)}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event(
        "window-add-selection",
        %{"person" => person, "date" => date, "start" => from, "end" => to},
        socket
      ) do
    a = socket.assigns

    with true <- a.window_selecting and Ritmica.Scheduling.Windows.can_edit?(a.organization),
         {:ok, id} <- id_param(person),
         true <- Enum.any?(a.performers, &(&1.id == id)),
         {:ok, left} <- NaiveDateTime.from_iso8601(date <> "T" <> from <> ":00"),
         {:ok, right} <- NaiveDateTime.from_iso8601(date <> "T" <> to <> ":00"),
         true <- NaiveDateTime.compare(left, right) == :lt,
         {opens, closes} <-
           Ritmica.Organizations.Branch.window_bounds(a.branch, NaiveDateTime.to_date(left)),
         true <-
           NaiveDateTime.compare(left, opens) != :lt and
             NaiveDateTime.compare(right, closes) != :gt do
      entry = %{
        person: id,
        starts: NaiveDateTime.to_iso8601(left),
        finish: NaiveDateTime.to_iso8601(right)
      }

      {:noreply, toggle_window(socket, entry)}
    else
      _ -> {:noreply, put_flash(socket, :error, gettext("Проверьте начало и конец интервала."))}
    end
  end

  def handle_event("window-drop", %{"index" => raw}, socket) do
    case Integer.parse(raw) do
      {i, ""} when i >= 0 -> {:noreply, update(socket, :window_selection, &List.delete_at(&1, i))}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("window-new", _, socket),
    do:
      {:noreply,
       socket
       |> assign(window_selection: [], split_series: false)
       |> open_window_editor()}

  def handle_event("window-batch", _, socket), do: {:noreply, open_window_editor(socket)}

  def handle_event("window-explain", %{"person" => person, "start" => raw} = inputs, socket) do
    a = socket.assigns

    reason =
      with {:ok, person} <- id_param(person),
           {:ok, service} <- id_param(inputs["service"] || a.params["window_service"]),
           true <- service in a.window_service_ids,
           {:ok, wall} <-
             NaiveDateTime.from_iso8601(if(byte_size(raw) == 16, do: raw <> ":00", else: raw)),
           {:ok, start} <- DateTime.from_naive(wall, a.branch.time_zone),
           {:ok, reason} <-
             Ritmica.Scheduling.Windows.explain(
               a.actor,
               a.organization.id,
               a.branch.id,
               person,
               service,
               start,
               id_param_value(a.params["window_form"])
             ) do
        case reason do
          :unpublished -> gettext("Услуга недоступна в этой форме")
          :restricted -> gettext("Старт ограничен ручным правилом")
          :busy -> gettext("Время занято или закрыто")
          {:short, n} -> gettext("Не хватает %{minutes} мин.", minutes: n)
          :outside_online -> gettext("Вне часов онлайн-записи")
          :outside_horizon -> gettext("Вне периода записи")
          :available -> gettext("Время доступно")
        end
      else
        _ -> gettext("Проверьте назначение услуги и местное время")
      end

    {:noreply, assign(socket, window_reason: reason)}
  end

  def handle_event("apply-journal-filter", %{"field" => field} = inputs, socket)
      when field in ["staff", "window_service", "spaces"] do
    a = socket.assigns

    items =
      case field do
        "staff" -> a.performers
        "spaces" -> a.journal_spaces
        _ -> Enum.reject(a.services, &(&1.service_type == "group"))
      end

    requested = MapSet.new(List.wrap(inputs["ids"]))

    selected =
      for item <- items, inputs["all"] != "all", to_string(item.id) in requested, do: item.id

    params = journal_params(a) |> Map.put(field, Enum.join(selected, ","))

    params =
      if field == "staff",
        do:
          params
          |> Map.delete("performer")
          |> Map.put(
            "view",
            if(a.filters[:spaces_mode], do: "day", else: staff_view(selected, nil))
          ),
        else: params

    {:noreply, push_patch(socket, to: journal_path(a.organization.id, a.branch.id, params))}
  end

  def handle_event("window-filter", %{"window_form" => form}, socket) do
    a = socket.assigns

    {:noreply,
     push_patch(socket,
       to:
         journal_path(
           a.organization.id,
           a.branch.id,
           Map.put(journal_params(a), "window_form", form)
         )
     )}
  end

  def handle_event("window-remove", %{"id" => raw_id}, socket) do
    a = socket.assigns

    with {:ok, id} <- id_param(raw_id),
         %{revision: revision} <- Enum.find(a.manual_windows, &(&1.id == id)),
         {:ok, _} <-
           Ritmica.Scheduling.Windows.remove(
             a.actor,
             a.organization.id,
             a.branch.id,
             id,
             revision
           ) do
      {:noreply, refresh(socket)}
    else
      _ ->
        {:noreply, put_flash(socket, :error, gettext("Расписание изменилось. Обновите журнал."))}
    end
  end

  def handle_event(
        "calendar-new",
        %{"starts" => starts, "staff_id" => staff} = attrs,
        %{assigns: %{windows_mode: true}} = socket
      ) do
    a = socket.assigns

    with {:ok, id} <- id_param(staff),
         true <- Enum.any?(a.performers, &(&1.id == id)),
         {:ok, time} <- NaiveDateTime.from_iso8601(starts),
         {opens, closes} <-
           Ritmica.Organizations.Branch.window_bounds(a.branch, NaiveDateTime.to_date(time)),
         true <-
           NaiveDateTime.compare(time, opens) != :lt and
             NaiveDateTime.compare(time, closes) == :lt do
      finish =
        case NaiveDateTime.from_iso8601(attrs["finish"] || "") do
          {:ok, finish} -> finish
          _ -> NaiveDateTime.add(time, a.branch.booking_step_minutes, :minute)
        end

      finish = Enum.min([finish, closes], NaiveDateTime)
      entry = %{person: id, starts: starts, finish: NaiveDateTime.to_iso8601(finish)}

      if a.window_selecting do
        {:noreply, toggle_window(socket, entry)}
      else
        query =
          Map.merge(journal_params(a), %{
            "window" => "1",
            "starts" => starts,
            "staff_id" => staff,
            "finish" => entry.finish
          })

        {:noreply,
         socket
         |> assign(window_selection: [], split_series: false)
         |> push_patch(to: journal_path(a.organization.id, a.branch.id, query))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("calendar-booking-details", %{"id" => raw_id}, socket) do
    with {:ok, id} <- visible_calendar_booking(socket, raw_id),
         %{actor: actor, organization: org} = socket.assigns,
         {:ok, details} <- RitmicaWeb.JournalBooking.details(actor, org.id, id) do
      {:reply, Map.put(details, :ok, true), socket}
    else
      _ -> {:reply, %{ok: false, error: gettext("Запись недоступна.")}, socket}
    end
  end

  def handle_event("calendar-booking-status", %{"id" => raw_id} = params, socket) do
    with {:ok, id} <- visible_calendar_booking(socket, raw_id),
         %{actor: actor, organization: org} = socket.assigns,
         {:ok, _} <- RitmicaWeb.JournalBooking.change_status(actor, org.id, id, params) do
      {:reply, %{ok: true}, refresh(socket)}
    else
      {:error, reason} ->
        {:reply, %{ok: false, error: RitmicaWeb.JournalBooking.error_message(reason)}, socket}
    end
  end

  def handle_event("calendar-cancel-break", %{"key" => key}, socket) do
    with true <- authenticated?(socket),
         %{
           actor: actor,
           organization: %{role: role, id: org},
           branch: %{id: branch},
           visit: nil,
           calendar_data: %{breaks: breaks}
         }
         when role in [:owner, :admin] <-
           socket.assigns,
         %{
           key: ^key,
           resourceId: staff,
           start: <<day::binary-size(10), _::binary>>,
           from: from,
           to: to
         } <- Enum.find(breaks, &(&1.key == key)),
         {:ok, performer} <- id_param(staff),
         {:ok, date} <- Date.from_iso8601(day),
         {:ok, :saved} <- Scheduling.cancel_break(actor, org, branch, performer, date, {from, to}) do
      {:reply, %{ok: true}, socket |> refresh() |> put_result(:break_cancelled)}
    else
      _ -> {:reply, %{ok: false, error: gettext("Не удалось отменить перерыв.")}, socket}
    end
  end

  def handle_event("calendar-open", %{"id" => "reservation-" <> raw_id}, socket) do
    with true <- authenticated?(socket),
         %{organization: %{role: role} = org, branch: branch, visit: nil, reservation_rows: rows}
         when role in [:owner, :admin] <- socket.assigns,
         {:ok, id} <- id_param(raw_id),
         true <- Enum.any?(rows, &(&1.reservation.id == id)) do
      params = Map.merge(journal_params(socket.assigns), %{"new" => "1", "reservation" => raw_id})
      {:noreply, push_patch(socket, to: journal_path(org.id, branch.id, params))}
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("calendar-open", %{"id" => "group-" <> raw_id}, socket) do
    with true <- authenticated?(socket),
         {:ok, id} <- id_param(raw_id),
         %{organization: org, branch: branch, group_rows: groups, visit: nil} <- socket.assigns,
         %{} = row <- Enum.find(groups, &(&1.session.id == id)) do
      {:noreply,
       push_patch(socket,
         to:
           RitmicaWeb.ScheduleDrawer.path(
             journal_path(org.id, branch.id, journal_params(socket.assigns)),
             row.series_kind,
             id
           )
       )}
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event(
        "calendar-open",
        %{"id" => "personal-window-" <> raw},
        %{assigns: %{filters: %{spaces_mode: true}}} = socket
      ),
      do: handle_event("calendar-open", %{"id" => "group-" <> raw}, socket)

  def handle_event("calendar-open", %{"id" => "personal-window-" <> raw}, socket) do
    with true <- authenticated?(socket),
         %{organization: %{role: role} = org, branch: branch, visit: nil}
         when role in [:owner, :admin] <- socket.assigns,
         true <- Ritmica.Permissions.available?(org, :book),
         {:ok, id} <- id_param(raw),
         {:ok,
          %{
            remaining: 1,
            can_book?: true,
            closing?: false,
            session: %{cancelled_at: nil, attendance_closed_at: nil}
          }} <-
           Ritmica.Scheduling.Groups.session(
             socket.assigns.actor,
             org.id,
             branch.id,
             id,
             :personal
           ) do
      params =
        Map.merge(journal_params(socket.assigns), %{"new" => "1", "personal_window" => raw})

      {:noreply, push_patch(socket, to: journal_path(org.id, branch.id, params))}
    else
      _ ->
        {:noreply,
         socket
         |> refresh()
         |> put_result(:personal_window_unavailable)}
    end
  end

  def handle_event("calendar-open", %{"id" => raw_id}, socket) do
    with true <- authenticated?(socket),
         {:ok, id} <- id_param(raw_id),
         %{organization: org, rows: rows, visit: nil} <- socket.assigns,
         true <- Enum.any?(rows, &(&1.booking.id == id)) do
      {:noreply, push_patch(socket, to: visit_path(org.id, id, journal_params(socket.assigns)))}
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event(
        "calendar-new",
        %{"starts" => starts, "space_id" => raw, "kind" => "booking"},
        socket
      ) do
    with true <- authenticated?(socket),
         %{
           organization: %{role: role} = org,
           branch: branch,
           visit: nil,
           filters: filters,
           journal_spaces: spaces
         }
         when role in [:owner, :admin] <- socket.assigns,
         true <- filters[:spaces_mode] && Ritmica.Permissions.available?(org, :book),
         true <- is_binary(starts),
         {:ok, _} <- NaiveDateTime.from_iso8601(starts),
         {:ok, id} <- id_param(raw),
         true <- Enum.any?(spaces, &(&1.id == id)) do
      params =
        Map.merge(journal_params(socket.assigns), %{
          "new" => "1",
          "starts" => starts,
          "space_id" => to_string(id)
        })

      {:noreply, push_patch(socket, to: journal_path(org.id, branch.id, params))}
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event(
        "calendar-new",
        %{"starts" => starts, "staff_id" => performer, "kind" => kind},
        socket
      )
      when kind in ["group-schedule", "personal-schedule"] do
    type = if kind == "personal-schedule", do: :personal, else: :group

    with true <- authenticated?(socket),
         %{organization: org, branch: branch, visit: nil, performers: people} <- socket.assigns,
         true <- GroupsLive.can_create_schedule?(org, type),
         {:ok, id} <- id_param(performer),
         true <- Enum.any?(people, &(&1.id == id && &1.active)),
         {:ok, _} <- NaiveDateTime.from_iso8601(starts) do
      params =
        Map.merge(journal_params(socket.assigns), %{
          "group_schedule" => if(type == :personal, do: "personal", else: "1"),
          "starts" => starts,
          "staff_id" => performer
        })

      {:noreply, push_patch(socket, to: journal_path(org.id, branch.id, params))}
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("calendar-new", %{"starts" => starts, "staff_id" => performer} = slot, socket) do
    %{organization: org, branch: branch, visit: visit} = socket.assigns

    if authenticated?(socket) && org && org.role != :performer && branch && !visit &&
         is_binary(starts) && is_binary(performer) do
      params =
        Map.merge(
          journal_params(socket.assigns),
          %{"new" => "1", "starts" => starts, "staff_id" => performer, "kind" => slot["kind"]}
        )

      {:noreply, push_patch(socket, to: journal_path(org.id, branch.id, params))}
    else
      {:noreply, refresh(socket)}
    end
  end

  def handle_event(action, _, socket) when action in ["calendar-issue", "calendar-revoke"] do
    with true <- authenticated?(socket),
         %{organization: %{role: :performer, id: org}, actor: actor} <- socket.assigns do
      case action do
        "calendar-issue" ->
          case CalendarFeed.issue(actor, org) do
            {:ok, url} ->
              {:noreply,
               assign(socket,
                 feed_url: url,
                 feed_active?: true,
                 feed_notice: gettext("Ссылка создана.")
               )}

            {:error, _} ->
              {:noreply, assign(socket, feed_notice: gettext("Не удалось создать ссылку."))}
          end

        "calendar-revoke" ->
          case CalendarFeed.revoke(actor, org) do
            {:ok, _} ->
              {:noreply,
               assign(socket,
                 feed_url: nil,
                 feed_active?: false,
                 feed_notice: gettext("Ссылка отозвана.")
               )}

            {:error, _} ->
              {:noreply, assign(socket, feed_notice: gettext("Не удалось отозвать ссылку."))}
          end
      end
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("dismiss-journal-result", %{"token" => token}, socket) do
    if token == socket.assigns.result_token,
      do: {:noreply, put_result(socket, nil)},
      else: {:noreply, socket}
  end

  def handle_event(_, _, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_info(message, socket)
      when message in [:visit_changed, :workplace_access_changed, :schedule_record_changed],
      do: {:noreply, refresh(socket)}

  def handle_info({:notification, :journal_schedule, %{"org" => org} = scope}, socket) do
    a = socket.assigns

    if a.organization && a.organization.id == org && a.branch &&
         scope["branch"] in [nil, a.branch.id] do
      {:noreply, refresh(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(
        {:group_schedule_created, _, %Date{} = day, count},
        %{assigns: %{params: %{"group_schedule" => kind}}} = socket
      )
      when kind in ["1", "personal"] do
    {:noreply, return_to_saved_day(socket, day, %{groups_created: count})}
  end

  def handle_info({:group_schedule_created, _, _, _}, socket), do: {:noreply, socket}

  def handle_info(:window_removed, socket) do
    a = socket.assigns

    {:noreply,
     socket
     |> assign(window_selection: [], split_series: false)
     |> push_patch(to: journal_path(a.organization.id, a.branch.id, journal_params(a)))}
  end

  def handle_info({:windows_applied, day, time, person, count}, socket) do
    socket = assign(socket, window_selection: [], window_selecting: false, split_series: false)

    {:noreply,
     return_to_saved_day(socket, day, %{
       windows_saved: count,
       time: time,
       day: day,
       person: person
     })}
  end

  def handle_info({:visit_comment_undo_expired, id, token}, socket) do
    if match?(%{id: ^id}, socket.assigns.visit) ||
         match?(%{visit: %{id: ^id}}, socket.assigns.visit_drawer) do
      send_update(RitmicaWeb.VisitComment,
        id: "comment-editor-#{id}",
        expire_undo: token
      )
    end

    {:noreply, socket}
  end

  def handle_info({:journal_moved, id}, socket),
    do: {:noreply, socket |> refresh() |> put_result({:moved, id})}

  def handle_info({:journal_session_moved, _id}, socket),
    do: {:noreply, refresh(socket)}

  def handle_info({:journal_created, id, day}, socket),
    do: {:noreply, return_to_saved_day(socket, day, {:booking, id})}

  def handle_info(
        {:journal_editor_closed, _},
        %{assigns: %{visit_drawer: %{}, organization: org, branch: branch, params: params} = a} =
          socket
      ) do
    base = journal_path(org.id, branch.id, journal_params(a))

    {:noreply,
     push_patch(socket, to: RitmicaWeb.ScheduleDrawer.visit_return(base, params), replace: true)}
  end

  def handle_info({:journal_editor_closed, day}, socket),
    do: {:noreply, return_to_saved_day(socket, day, nil)}

  def handle_info({:journal_break_saved, day}, socket),
    do: {:noreply, return_to_saved_day(socket, day, :break)}

  def handle_info(
        {:journal_saved, id},
        %{assigns: %{visit_drawer: %{}, organization: org, branch: branch, params: params} = a} =
          socket
      ) do
    base = journal_path(org.id, branch.id, journal_params(a))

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

  def handle_info({:journal_saved, id}, socket) do
    %{organization: org} = socket.assigns

    if id && org do
      {:noreply,
       push_patch(socket,
         to: visit_path(org.id, id, journal_params(socket.assigns)),
         replace: true
       )}
    else
      {:noreply, refresh(socket)}
    end
  end

  defp return_to_saved_day(socket, saved_day, result) do
    %{organization: org, branch: branch, day: anchor, view: view} = socket.assigns
    first = period_start(view, anchor)
    day = selected_day(to_string(saved_day), anchor)
    current_period = Date.range(first, Date.add(first, period_size(view) - 1))
    params = journal_params(socket.assigns)
    params = if day in current_period, do: params, else: Map.put(params, "day", day)

    socket
    |> assign(pending_result: result)
    |> push_patch(to: journal_path(org.id, branch.id, params), replace: true)
  end

  defp journal_title(_), do: gettext("Расписание")

  defp work_error(:access), do: gettext("Объект недоступен. Возможно, ваши права изменились.")
  defp work_error(:read), do: gettext("Не удалось загрузить данные кабинета.")

  defp work_error(:staff_profile_required),
    do:
      gettext(
        "Для работы нужна активная карточка сотрудника в доступном вам филиале. Обратитесь к владельцу организации."
      )

  defp work_error(:filters), do: gettext("Проверьте фильтры журнала.")

  defp refresh(socket) do
    if authenticated?(socket) do
      with {:ok, organizations} <- Organizations.list_for_account(socket.assigns.actor) do
        socket
        |> assign(organizations: organizations, error: nil)
        |> load(socket.assigns.live_action, socket.assigns.params)
      end
    else
      socket |> clear_context() |> redirect(to: "/admin/sign-in")
    end
  rescue
    DBConnection.ConnectionError -> socket |> clear_context() |> assign(error: :read)
  end

  defp load(socket, :journal, %{"org" => raw_org, "branch" => raw_branch} = params) do
    with {:ok, org, branches} <- journal_context(socket, raw_org),
         {:ok, selected} <- branch_in(branches, raw_branch),
         {:ok, branch} <- Organizations.get_branch(socket.assigns.actor, org.id, selected.id) do
      socket
      |> load_journal(org, branches, branch, params)
      |> clear_visit()
      |> assign(
        session_drawer:
          RitmicaWeb.ScheduleDrawer.session(socket.assigns.actor, org, branch, params)
      )
      |> assign(
        visit_drawer: RitmicaWeb.ScheduleDrawer.visit(socket.assigns.actor, org, branch, params)
      )
      |> assign(new_booking: new_booking(org, params, socket.assigns.actor, branch))
    else
      {:error, :staff_profile_required} ->
        socket |> clear_context() |> assign(error: :staff_profile_required)

      _ ->
        unavailable(socket)
    end
  end

  defp load(socket, :visit, %{"org" => raw_org, "id" => raw_id} = params) do
    actor = socket.assigns.actor

    with {:ok, org, branches} <- journal_context(socket, raw_org),
         {:ok, id} <- id_param(raw_id),
         {:ok, visit} <- Visit.get(actor, org.id, id),
         {:ok, branch} <- Organizations.get_branch(actor, org.id, visit.branch_id),
         {:ok, history} <- history(params["tab"], actor, org.id, id) do
      params = Map.put_new(params, "day", Date.to_iso8601(DateTime.to_date(visit.starts_at)))

      socket
      |> load_journal(org, branches, branch, params)
      |> assign(new_booking: nil, session_drawer: nil, visit_drawer: nil)
      |> assign_visit(visit, history, params)
      |> assign(personal_series: personal_series_link(actor, org, branch, visit))
      |> assign_client_link(actor, org.id, visit.customer.id, params)
      |> assign(
        group_return: group_return(org, branch, visit, params),
        conversion_return: conversion_return(org, params)
      )
      |> subscribe_visit(Visit.topic(org.id, id))
    else
      {:error, :staff_profile_required} ->
        socket |> clear_context() |> assign(error: :staff_profile_required)

      _ ->
        unavailable(socket)
    end
  end

  defp journal_context(socket, raw_org) do
    case context(socket, raw_org) do
      {:ok, org, []} = result ->
        if Ritmica.Permissions.own_only?(org), do: {:error, :staff_profile_required}, else: result

      result ->
        result
    end
  end

  defp branch_in(branches, raw_branch) do
    with {:ok, id} <- id_param(raw_branch),
         %{} = branch <- Enum.find(branches, &(&1.id == id)) do
      {:ok, branch}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp toggle_window(socket, entry) do
    update(socket, :window_selection, fn list ->
      cond do
        entry in list -> List.delete(list, entry)
        length(list) < 104 -> list ++ [entry]
        true -> list
      end
    end)
  end

  defp open_window_editor(socket) do
    a = socket.assigns
    params = Map.put(journal_params(a), "window", "1")
    selection = List.first(a.window_selection)

    params =
      if selection && selection[:kind] == :closed,
        do: Map.put(params, "kind", "closed"),
        else: params

    push_patch(socket, to: journal_path(a.organization.id, a.branch.id, params))
  end

  defp load_journal(socket, org, branches, branch, params) do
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
    payments? = Journal.payment_filter_available?(actor, org.id)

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
         {:ok, rows} <- Journal.list(actor, org.id, branch.id, first, @views[view], filters),
         {:ok, group_rows} <- journal_groups(actor, org, branch, first, view, filters),
         {:ok, reservations} <-
           BookingReservations.list(actor, org.id, branch.id, first, period_size(view), filters),
         reservations = if(:confirmed in selected, do: reservations, else: []),
         rows = Enum.filter(rows, &(row_status(&1.booking) in selected)),
         group_rows =
           group_rows
           |> Enum.filter(
             &(&1.series_kind == :group && !&1.session.cancelled_at &&
                 group_display_status(&1.session) in selected)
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
           calendar_data(
             actor,
             org,
             branch,
             first,
             view,
             Map.merge(filters, %{windows_mode: windows_mode, spaces_mode: space_state.mode}),
             rows,
             group_rows,
             reservations,
             personal_windows
           ) do
      people = Enum.filter(performers, &(&1.active and (staff == [] or &1.id in staff)))
      dates = Date.range(first, Date.add(first, period_size(view) - 1))

      {:ok, manual} =
        if windows_mode or pro_schedule,
          do:
            Ritmica.Scheduling.Windows.list(
              actor,
              org.id,
              branch.id,
              dates,
              Enum.map(people, & &1.id)
            ),
          else: {:ok, []}

      {:ok, forms} =
        if windows_mode,
          do: Ritmica.Scheduling.Windows.public_forms(actor, org.id, branch.id),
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
        if windows_mode and
             (params["window_service"] not in [nil, ""] or params["window_form"] not in [nil, ""]) do
          bands =
            slots
            |> Enum.uniq_by(&{&1.performer_id, &1.starts_at})
            |> Enum.map(fn slot ->
              %{
                resourceId: to_string(slot.performer_id),
                start: calendar_time(slot.starts_at, branch),
                end:
                  calendar_time(
                    DateTime.add(slot.starts_at, branch.booking_step_minutes, :minute),
                    branch
                  ),
                display: "background",
                backgroundColor: "var(--hover)"
              }
            end)

          %{calendar | windows: bands}
        else
          calendar
        end

      manual_events =
        if pro_schedule || (windows_mode && params["window_form"] in [nil, ""]) do
          names = Map.new(services, &{&1.id, &1.name})

          for w <- manual do
            label =
              cond do
                w.kind == :closed -> gettext("Закрыто")
                w.service_ids == nil -> gettext("Любая услуга")
                true -> Enum.map_join(w.service_ids, ", ", &Map.get(names, &1, gettext("Услуга")))
              end

            %{
              id: "manual-#{w.id}",
              resourceId: to_string(w.performer_id),
              start: calendar_time(w.starts_at, branch),
              end: calendar_time(w.ends_at, branch),
              display: "background",
              extendedProps: %{
                manualLabel: label,
                closed: w.kind == :closed,
                windowId: to_string(w.id)
              }
            }
          end
        else
          []
        end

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
            calendar && Map.put(calendar, :manualWindows, manual_events),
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
           Ritmica.Scheduling.Windows.slots(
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
    case Ritmica.Organizations.OwnerSetup.progress(actor, id) do
      {:ok, %{next: action}} -> action
      _ -> nil
    end
  end

  defp setup_action(_, _), do: nil

  defp journal_services(actor, org, branch) do
    if Ritmica.Permissions.available?(org, :catalog),
      do: Catalog.branch_services(actor, org.id, branch.id),
      else: Ritmica.Scheduling.Windows.journal_services(actor, org.id, branch.id)
  end

  defp journal_performers(actor, %{role: :performer} = org, branch),
    do: Journal.performers(actor, org.id, branch.id)

  defp journal_performers(actor, org, branch),
    do: Journal.performers(actor, org.id, branch.id, :history)

  defp assign_visit(socket, visit, history, params) do
    tab = if params["tab"] in ["history", "notes"], do: params["tab"], else: "details"
    assign(socket, visit: visit, history: history, tab: tab)
  end

  defp history("history", actor, org, id), do: Journal.booking_history(actor, org, id)
  defp history(_, _, _, _), do: {:ok, []}

  defp unavailable(socket), do: socket |> clear_context() |> assign(error: :access)

  defp clear_context(socket) do
    socket
    |> clear_visit()
    |> assign(
      session_drawer: nil,
      visit_drawer: nil,
      organization: nil,
      branches: [],
      branch: nil,
      performers: [],
      services: [],
      journal_result: nil,
      rows: [],
      group_rows: [],
      reservation_rows: [],
      new_booking: nil,
      calendar_data: nil,
      feed_url: nil,
      feed_notice: nil
    )
  end

  defp clear_visit(socket) do
    socket
    |> subscribe_visit(nil)
    |> assign(
      visit: nil,
      group_return: nil,
      conversion_return: nil,
      history: [],
      tab: "details"
    )
  end

  defp subscribe_visit(socket, topic) do
    if connected?(socket) && socket.assigns.topic != topic do
      if socket.assigns.topic,
        do: Phoenix.PubSub.unsubscribe(Ritmica.PubSub, socket.assigns.topic)

      if topic, do: Phoenix.PubSub.subscribe(Ritmica.PubSub, topic)
    end

    assign(socket, topic: topic)
  end

  defp selected_day(value, today) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, %Date{year: year} = date} when year in 1900..9998 -> date
      _ -> today
    end
  end

  defp selected_day(_, today), do: today

  defp visible_calendar_booking(socket, raw_id) do
    with true <- authenticated?(socket),
         %{organization: %{role: role}, visit: nil, rows: rows} when role in [:owner, :admin] <-
           socket.assigns,
         {:ok, id} <- id_param(raw_id),
         true <- Enum.any?(rows, &(&1.booking.id == id)) do
      {:ok, id}
    else
      _ -> {:error, :not_found}
    end
  end

  defp journal_filters(params, payments?) do
    Enum.reduce_while(
      [
        {"performer", :performer_id},
        {"staff", :performer_ids},
        {"service", :service_id},
        {"status", :display_status},
        {"payment_status", :payment_status}
      ],
      {:ok, %{}},
      fn {param, key}, {:ok, filters} ->
        case filter_value(key, params[param], payments?) do
          {:ok, nil} ->
            {:cont, {:ok, filters}}

          {:ok, {field, value}} when key == :display_status ->
            {:cont, {:ok, Map.put(filters, field, value)}}

          {:ok, value} ->
            {:cont, {:ok, Map.put(filters, key, value)}}

          error ->
            {:halt, error}
        end
      end
    )
  end

  defp filter_value(_, value, _) when value in [nil, ""], do: {:ok, nil}

  defp filter_value(field, value, _) when field in [:performer_id, :service_id],
    do: filter_result(id_param(value))

  defp filter_value(:performer_ids, value, _)
       when is_binary(value) and byte_size(value) <= 2_000 do
    ids = value |> String.split(",") |> Enum.map(&id_param/1)

    if length(ids) <= 100 && Enum.all?(ids, &match?({:ok, _}, &1)),
      do: {:ok, ids |> Enum.map(&elem(&1, 1)) |> Enum.uniq()},
      else: {:error, :invalid_filters}
  end

  defp filter_value(:display_status, value, _) do
    case Enum.find(@statuses, &(Atom.to_string(&1) == value)) do
      nil -> {:error, :invalid_filters}
      :payment_hold -> {:ok, {:payment_hold, true}}
      status when status in [:waiting, :acknowledged, :arrived] -> {:ok, {:attendance, status}}
      status -> {:ok, {:status, status}}
    end
  end

  defp filter_value(:payment_status, value, true),
    do: filter_result(Map.fetch(localized_payment_filters(), value))

  defp filter_value(:payment_status, _, false), do: {:error, :forbidden}

  defp filter_value(_, _, _), do: {:error, :invalid_filters}

  defp filter_result({:ok, value}), do: {:ok, value}
  defp filter_result(_), do: {:error, :invalid_filters}

  defp selected_statuses(params) do
    case params["statuses"] || params["status"] do
      nil ->
        @journal_statuses

      value when is_binary(value) ->
        names = String.split(value, ",")
        Enum.filter(@journal_statuses, &(to_string(&1) in names))

      _ ->
        []
    end
  end

  defp journal_params(assigns) do
    %{"day" => Date.to_iso8601(assigns.day), "view" => assigns.view}
    |> Map.merge(
      Map.take(
        assigns.params,
        ~w(scope mode return_view window_service window_form grouping spaces mobile_space)
      )
    )
    |> maybe_param(
      "staff",
      assigns.filters[:performer_ids] && Enum.join(assigns.filters.performer_ids, ",")
    )
    |> maybe_param(
      "scale",
      if(assigns.params["scale"] in ~w(5 10 15), do: assigns.params["scale"])
    )
    |> maybe_param(
      "statuses",
      if(is_binary(assigns.params["statuses"]), do: assigns.params["statuses"])
    )
    |> maybe_param("service", assigns.filters[:service_id])
    |> maybe_param(
      "status",
      assigns.filters[:attendance] || assigns.filters[:status] ||
        (assigns.filters[:payment_hold] && :payment_hold)
    )
    |> maybe_param(
      "color",
      if(color_mode(assigns.params["color"]) != "status", do: assigns.params["color"])
    )
    |> maybe_param("performer", assigns.filters[:performer_id])
    |> maybe_param("payment_status", assigns.filters[:payment_status])
    |> maybe_param("from_client", assigns.params["from_client"])
    |> maybe_param("from_group", assigns.params["from_group"])
    |> maybe_param("from_personal", assigns.params["from_personal"])
    |> maybe_param("series_dialog", assigns.params["series_dialog"])
    |> Map.merge(
      Map.take(
        assigns.params,
        ~w(from_conversion conversion_branch connection from to sort before network_return customer_history_return) ++
          OperationsLive.CustomerCard.visit_keys()
      )
    )
  end

  defp maybe_param(params, _, nil), do: params
  defp maybe_param(params, key, value), do: Map.put(params, key, to_string(value))

  defp conversion_return(org, %{"from_conversion" => "1"} = params) do
    if GrowthLive.advertising_sections(org) != [] do
      filters = Map.take(params, ~w(connection from to sort before))
      GrowthLive.path(org.id, :conversions, id_param_value(params["conversion_branch"]), filters)
    end
  end

  defp conversion_return(_, _), do: nil

  defp id_param_value(value) do
    case id_param(value) do
      {:ok, id} -> id
      _ -> nil
    end
  end

  defp personal_series_link(actor, org, branch, %{session_id: id}) when is_integer(id) do
    with true <- GroupsLive.personal?(org) && GroupsLive.manager?(org),
         {:ok, details} <-
           Ritmica.Scheduling.Groups.session(actor, org.id, branch.id, id, :personal),
         {:ok, %{dates: dates}} <-
           Ritmica.Scheduling.Groups.series(
             actor,
             org.id,
             branch.id,
             details.series.id,
             :personal
           ) do
      %{
        path:
          GroupsLive.path(
            org.id,
            branch.id,
            %{"schedule" => "dates", "source" => details.series.id},
            :personal
          ),
        number: Enum.find_index(dates, &(&1.session.id == id)) + 1,
        count: length(dates)
      }
    else
      _ -> nil
    end
  end

  defp personal_series_link(_, _, _, _), do: nil

  defp group_return(
         org,
         branch,
         %{session_id: id, starts_at: starts},
         %{"from_group" => origin} = params
       )
       when not is_nil(id) and origin in ["1", "journal", "day-overview"] do
    context = Map.put_new(Map.take(params, @journal_params), "day", DateTime.to_date(starts))

    case origin do
      "journal" ->
        GroupsLive.from_journal(
          org.id,
          branch.id,
          id,
          context,
          if(params["from_personal"] == "1", do: :personal, else: :group)
        )

      "day-overview" ->
        GroupsLive.session_path(org.id, branch.id, id, %{
          "day" => context["day"],
          "from" => origin
        })

      "1" ->
        personal? = params["from_personal"] == "1"
        keys = if personal?, do: ["day", "series_dialog"], else: ["day"]

        GroupsLive.session_path(
          org.id,
          branch.id,
          id,
          params |> Map.merge(context) |> Map.take(keys),
          if(personal?, do: :personal, else: :group)
        )
    end
  end

  defp group_return(_, _, _, _), do: nil

  defp assign_client_link(socket, actor, org, customer_id, params) do
    case Ritmica.Customers.get(actor, org, customer_id) do
      {:ok, customer} ->
        client_path =
          OperationsLive.path(org, :clients, customer.branch_id, %{"client" => customer_id})

        return_path =
          if id_param(params["from_client"]) == {:ok, customer_id} do
            OperationsLive.path(
              org,
              :clients,
              customer.branch_id,
              OperationsLive.CustomerCard.return_params(params, customer_id)
            )
          end

        assign(socket, client_path: client_path, client_return: return_path)

      _ ->
        assign(socket, client_path: nil, client_return: nil)
    end
  end

  defp new_booking(%{role: role} = org, %{"new" => "1", "reservation" => raw_id}, actor, branch)
       when role in [:owner, :admin] do
    with {:ok, id} <- id_param(raw_id),
         {:ok, row} <- BookingReservations.get(actor, org.id, branch.id, id) do
      %{
        "reservation_id" => row.id,
        "space_id" => row.space_id && to_string(row.space_id),
        "local" => local(row.starts_at, branch.time_zone, "%Y-%m-%dT%H:%M"),
        "performer" => to_string(row.performer_id),
        "service" => to_string(row.service_id),
        "duration" => to_string(DateTime.diff(row.ends_at, row.starts_at, :minute)),
        "buffer" => to_string(row.buffer_after_minutes)
      }
    else
      _ -> nil
    end
  end

  defp new_booking(%{role: role} = org, %{"new" => "1", "personal_window" => raw}, actor, branch)
       when role in [:owner, :admin] do
    with true <- Ritmica.Permissions.available?(org, :book),
         {:ok, id} <- id_param(raw),
         {:ok,
          %{
            remaining: 1,
            can_book?: true,
            closing?: false,
            session: %{cancelled_at: nil, attendance_closed_at: nil} = row
          }} <-
           Ritmica.Scheduling.Groups.session(actor, org.id, branch.id, id, :personal) do
      %{
        "space_id" => row.space_id && to_string(row.space_id),
        "room" => row.room,
        "local" => local(row.starts_at, branch.time_zone, "%Y-%m-%dT%H:%M"),
        "performer" => to_string(row.performer_id),
        "service" => to_string(row.service_id),
        "duration" => to_string(DateTime.diff(row.ends_at, row.starts_at, :minute)),
        "buffer" => to_string(row.buffer_after_minutes)
      }
    else
      _ -> nil
    end
  end

  defp new_booking(org, %{"new" => "1"} = params, _, _) do
    action = if params["kind"] == "break", do: :edit_schedule, else: :book

    if Ritmica.Permissions.available?(org, action) do
      %{
        "local" => params["starts"],
        "performer" => params["staff_id"],
        "space_id" => params["space_id"],
        "kind" => params["kind"]
      }
    end
  end

  defp new_booking(_, _, _, _), do: nil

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
        case Journal.sessions(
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

      with {:ok, rows} <- Journal.sessions(actor, org.id, branch.id, day, @views[view], params) do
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

  defp calendar_data(_, %{role: :performer}, _, _, _, %{windows_mode: false}, _, _, _, _),
    do: {:ok, nil}

  defp calendar_data(
         actor,
         org,
         branch,
         day,
         view,
         filters,
         rows,
         groups,
         reservations,
         personal_windows
       ) do
    with {:ok,
          %{people: people, windows: windows, working_windows: working_windows, breaks: breaks}} <-
           calendar_windows(actor, org, branch, day, view, filters) do
      staff_ids = MapSet.new(people, & &1.id)

      people =
        if view == "list",
          do: [],
          else:
            Enum.uniq_by(
              people ++
                Enum.map(rows, & &1.performer) ++
                Enum.map(
                  groups ++ personal_windows,
                  &%{id: &1.session.performer_id, name: &1.trainer}
                ) ++
                Enum.map(reservations, &%{id: &1.reservation.performer_id, name: &1.trainer}),
              & &1.id
            )

      {:ok,
       %{
         editSpaces: Ritmica.Permissions.available?(org, :book),
         now: local(DateTime.utc_now(), branch.time_zone, "%Y-%m-%dT%H:%M"),
         openingHours: Ritmica.Organizations.Branch.opening_hours(branch),
         windowsMode: filters[:windows_mode],
         editWindows: Ritmica.Scheduling.Windows.can_open?(org),
         editClosures: Ritmica.Scheduling.Windows.can_edit?(org),
         branch: branch.id,
         day: Date.to_iso8601(day),
         view: view,
         step: branch.booking_step_minutes,
         resources:
           Enum.map(people, fn person ->
             %{
               id: to_string(person.id),
               title: person.name,
               extendedProps: %{
                 position: RitmicaWeb.StaffScheduleDialog.label(person),
                 photo: Map.get(person, :thumbnail_data),
                 scheduleActions:
                   org.role in [:owner, :admin] && MapSet.member?(staff_ids, person.id)
               }
             }
           end),
         scheduleSummary: %{
           planned: interval_minutes(working_windows),
           free: interval_minutes(windows)
         },
         workingWindows: Enum.map(working_windows, &calendar_window(&1, branch)),
         breaks: Enum.map(breaks, &calendar_break(&1, branch, org.role)),
         windows:
           Enum.map(windows, fn window ->
             Map.merge(calendar_window(window, branch), %{
               display: "background",
               backgroundColor: "var(--surface)"
             })
           end) ++
             Enum.map(personal_windows, fn %{session: session, service: service, trainer: trainer} ->
               %{
                 id: "personal-window-#{session.id}",
                 resourceId: to_string(session.performer_id),
                 start: calendar_time(session.starts_at, branch),
                 end: calendar_time(session.ends_at, branch),
                 display: "background",
                 backgroundColor: "transparent",
                 extendedProps: %{
                   personalWindow: true,
                   service: service,
                   trainer: trainer,
                   room: session.room,
                   space_id: session.space_id
                 }
               }
             end),
         events:
           Enum.map(standalone_rows(rows, groups), fn %{booking: b, customer: c, performer: p} =
                                                        row ->
             status = row_status(b)

             %{
               id: to_string(b.id),
               resourceId: to_string(p.id),
               start: calendar_time(b.starts_at, branch),
               end: calendar_time(b.ends_at, branch),
               title: "#{c.name}, #{b.terms["service_name"]}",
               startEditable:
                 !filters[:windows_mode] && view != "list" && b.status == :confirmed &&
                   !b.payment_hold &&
                   (is_nil(b.session_id) ||
                      (filters.spaces_mode && Ritmica.Permissions.available?(org, :reschedule))),
               extendedProps: %{
                 start: calendar_time(b.starts_at, branch),
                 status: status,
                 session_id: b.session_id,
                 room: b.room,
                 space_id: b.space && b.space.id,
                 customColor: b.editor_fields["color"],
                 performerColor: p[:schedule_color],
                 serviceColor: row[:service_color],
                 label: status_label(status),
                 customer: c.name,
                 service: b.terms["service_name"],
                 performer: p.name,
                 performer_id: p.id,
                 service_id: b.service_id
               }
             }
           end) ++
             Enum.map(
               groups,
               &group_event(
                 &1,
                 branch,
                 filters[:windows_mode],
                 GroupsLive.pro_schedule?(org),
                 filters.spaces_mode && Ritmica.Permissions.available?(org, :reschedule)
               )
             ) ++
             Enum.map(reservations, &reservation_event(&1, branch))
       }}
    end
  end

  defp reservation_event(
         %{reservation: row, trainer: trainer, service: service, room: room},
         branch
       ) do
    start = calendar_time(row.starts_at, branch)
    label = gettext("Резерв без клиента")

    %{
      id: "reservation-#{row.id}",
      resourceId: to_string(row.performer_id),
      start: start,
      end: calendar_time(row.ends_at, branch),
      title: "#{service}, #{label}",
      startEditable: false,
      extendedProps: %{
        reservation: true,
        room: room,
        space_id: row.space_id,
        start: start,
        status: :confirmed,
        label: label,
        customer: label,
        service: service,
        performer: trainer,
        performer_id: row.performer_id,
        service_id: row.service_id
      }
    }
  end

  defp group_display_status(session),
    do: if(session.cancelled_at, do: :cancelled, else: :confirmed)

  defp group_event(
         %{session: session, service: service, trainer: trainer} = row,
         branch,
         windows_mode,
         pro,
         movable
       ) do
    status = group_display_status(session)

    %{
      id:
        if(row.series_kind == :personal,
          do: "personal-window-#{session.id}",
          else: "group-#{session.id}"
        ),
      resourceId: to_string(session.performer_id),
      start: calendar_time(session.starts_at, branch),
      end: calendar_time(session.ends_at, branch),
      title: service,
      startEditable: movable && is_nil(session.cancelled_at),
      extendedProps: %{
        personalWindow: row.series_kind == :personal,
        start: calendar_time(session.starts_at, branch),
        status: status,
        room: session.room,
        space_id: session.space_id,
        groupEmpty: pro && is_nil(session.cancelled_at) && row.remaining == session.capacity,
        label:
          cond do
            row.series_kind == :personal && is_nil(session.cancelled_at) ->
              if row.remaining == 1, do: gettext("Свободно"), else: gettext("Записано")

            pro && is_nil(session.cancelled_at) ->
              gettext("%{booked} из %{total}",
                booked: session.capacity - row.remaining,
                total: session.capacity
              )

            windows_mode && is_nil(session.cancelled_at) ->
              gettext("Свободно %{left} из %{total}",
                left: row.remaining,
                total: session.capacity
              )

            true ->
              group_status(row)
          end,
        customer: service,
        service:
          if(row.series_kind == :personal,
            do: gettext("Персональное занятие"),
            else: gettext("Групповое занятие")
          ),
        service_id: session.service_id,
        performer: trainer,
        performer_id: session.performer_id
      }
    }
  end

  defp interval_minutes(rows),
    do: div(Enum.sum(Enum.map(rows, &DateTime.diff(&1.to, &1.from, :second))), 60)

  defp calendar_window(window, branch) do
    %{
      resourceId: to_string(window.performer_id),
      start: calendar_time(window.from, branch),
      end: calendar_time(window.to, branch)
    }
  end

  defp calendar_break(window, branch, role) when role in [:owner, :admin] do
    from = DateTime.to_unix(window.from, :microsecond)
    to = DateTime.to_unix(window.to, :microsecond)

    Map.merge(calendar_window(window, branch), %{
      key: "#{window.performer_id}:#{from}:#{to}",
      from: from,
      to: to
    })
  end

  defp calendar_break(window, branch, _role), do: calendar_window(window, branch)

  defp calendar_windows(_, _, _, _, view, filters) when view == "list" or filters.spaces_mode,
    do: {:ok, %{people: [], windows: [], working_windows: [], breaks: []}}

  defp calendar_windows(actor, org, branch, day, view, filters),
    do: Journal.free_windows(actor, org.id, branch.id, day, period_size(view), filters)

  # EventCalendar receives branch wall time on a UTC axis. The server resolves new
  # local selections against the IANA zone and offers distinct offsets at DST folds.
  defp calendar_time(datetime, branch),
    do: local(datetime, branch.time_zone, "%Y-%m-%dT%H:%M:%SZ")

  defp color_mode(value) when value in @colors, do: value
  defp color_mode(_), do: "status"

  defp put_result(socket, result) do
    token = if result, do: System.unique_integer([:positive]) |> Integer.to_string()
    assign(socket, journal_result: result, result_token: token)
  end

  defp controls_context(assigns) do
    Map.take(assigns, [
      :actor,
      :work_token,
      :purpose,
      :organization,
      :branch,
      :day,
      :performers,
      :services,
      :visit
    ])
    |> Map.put(
      :editor_access,
      {assigns.organization, Enum.map(assigns.branches, & &1.id),
       Enum.map(assigns.performers, & &1.id), Enum.map(assigns.services, & &1.id)}
    )
    |> Map.put(:journal_params, journal_params(assigns))
  end
end

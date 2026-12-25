defmodule RitmicaWeb.WorkplaceLive do
  import RitmicaWeb.WorkplaceLive.JournalFilters
  import RitmicaWeb.WorkplaceLive.JournalData
  @journal_statuses RitmicaWeb.WorkplaceLive.JournalFilters.statuses()
  @colors RitmicaWeb.WorkplaceLive.JournalFilters.colors()
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.JournalPaths, only: [journal_path: 3, visit_path: 3]
  import RitmicaWeb.WorkplaceScope
  import RitmicaWeb.JournalComponents

  alias Ritmica.{CalendarFeed, Organizations, Scheduling}

  alias RitmicaWeb.{
    GroupNavigation,
    JournalGrid,
    JournalPanels,
    JournalHeader,
    JournalWindows,
    OperationsNavigation,
    VisitSheet
  }

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: schedule_reconciliation()

    {:ok,
     assign(socket,
       journal_org: nil,
       journal_version: nil,
       occupancy: nil,
       background_key: nil,
       panel_stack: [],
       panel_back: nil,
       customer: nil,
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
       journal_page: nil,
       reservation_rows: [],
       day: nil,
       today: nil,
       view: "day",
       visit: nil,
       client_branch: nil,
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
  def handle_params(
        %{"via" => "setup"} = params,
        _,
        %{assigns: %{params: %{"via" => "setup"} = previous, organization: org, branch: branch}} =
          socket
      )
      when not is_map_key(params, "window") and not is_map_key(params, "group_schedule") and
             (is_map_key(previous, "window") or is_map_key(previous, "group_schedule")) and
             is_map(org) and is_map(branch) do
    {:noreply,
     push_navigate(socket, to: RitmicaWeb.SetupNavigation.path(org.id, branch.id), replace: true)}
  end

  def handle_params(params, uri, socket),
    do:
      {:noreply,
       socket
       |> assign(
         local_patch: local_patch?(socket.assigns.params, params),
         params: params,
         pending_result: nil
       )
       |> JournalPanels.prepare(params, uri)
       |> put_result(socket.assigns.pending_result)
       |> refresh(:patch)
       |> JournalPanels.track()}

  @impl true
  def handle_event(event, params, %{assigns: %{customer: %{client: _}}} = socket)
      when event in ["classify-customer", "save-consent"] do
    RitmicaWeb.OperationsLive.CustomerCard.submit(socket, event, params, &refresh/1)
  end

  def handle_event("journal-sort", %{"sort" => sort}, socket)
      when sort in ["", "date", "service"] do
    a = socket.assigns
    params = Map.put(journal_params(a), "journal_sort", sort)
    {:noreply, push_patch(socket, to: journal_path(a.organization.id, a.branch.id, params))}
  end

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

  def handle_event("journal-color", %{"color" => color}, socket) when color in @colors do
    a = socket.assigns
    params = Map.put(journal_params(a), "color", color)
    {:noreply, push_patch(socket, to: journal_path(a.organization.id, a.branch.id, params))}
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
            Ritmica.Scheduling.following_windows(a.actor, a.organization.id, a.branch.id, row.id),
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

    with true <- a.window_selecting and Ritmica.WindowAccess.can_edit?(a.organization),
         {:ok, id} <- id_param(person),
         true <- Enum.any?(a.performers, &(&1.id == id)),
         {:ok, left} <- NaiveDateTime.from_iso8601(date <> "T" <> from <> ":00"),
         {:ok, right} <- NaiveDateTime.from_iso8601(date <> "T" <> to <> ":00"),
         true <- NaiveDateTime.compare(left, right) == :lt,
         {opens, closes} <-
           Ritmica.Organizations.LocationDetails.window_bounds(
             a.branch,
             NaiveDateTime.to_date(left)
           ),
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

  def handle_event("window-check-change", _, socket),
    do: {:noreply, assign(socket, window_reason: nil)}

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
             Ritmica.Publication.Journal.explain_window(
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
          :busy -> gettext("Сотрудник занят. Выберите другое время")
          :closed -> gettext("Рабочее время закрыто. Проверьте расписание")
          {:short, n} -> gettext("Не хватает %{minutes} мин.", minutes: n)
          :outside_online -> gettext("Вне часов онлайн-записи")
          :outside_horizon -> gettext("Слишком рано или поздно для записи. Выберите другую дату")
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
            if(a.filters[:spaces_mode], do: "day", else: staff_view(selected, a.view))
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
           Ritmica.Scheduling.remove_window(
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
           Ritmica.Organizations.LocationDetails.window_bounds(
             a.branch,
             NaiveDateTime.to_date(time)
           ),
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

  def handle_event("calendar-booking-details", %{"id" => "group-" <> raw_id}, socket) do
    with {:ok, id} <- id_param(raw_id),
         %{actor: actor, organization: org, branch: branch, group_rows: groups, visit: nil} <-
           socket.assigns,
         true <- Enum.any?(groups, &(&1.session.id == id && &1.series_kind == :group)),
         {:ok, details} <- RitmicaWeb.JournalBooking.group_details(actor, org.id, branch.id, id) do
      {:reply, Map.put(details, :ok, true), socket}
    else
      _ -> {:reply, %{ok: false, error: gettext("Занятие недоступно.")}, socket}
    end
  end

  def handle_event("calendar-booking-details", %{"id" => raw_id}, socket) do
    with {:ok, id} <- visible_calendar_booking(socket, raw_id),
         %{actor: actor, organization: org} = socket.assigns,
         {:ok, details} <- RitmicaWeb.JournalBooking.details(actor, org.id, id) do
      allowed =
        Enum.filter(details.allowed, fn status ->
          permission = if status == "no_show", do: :transition, else: :attendance
          Ritmica.Permissions.available?(org, permission)
        end)

      {:reply,
       Map.merge(details, %{ok: true, allowed: allowed, label: status_label(details.status)}),
       socket}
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
    with %{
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
    with %{organization: %{role: role} = org, branch: branch, visit: nil, reservation_rows: rows}
         when role in [:owner, :admin] <- socket.assigns,
         {:ok, id} <- id_param(raw_id),
         true <- Enum.any?(rows, &(&1.reservation.id == id)) do
      open_calendar_editor(socket, org, branch, %{"new" => "1", "reservation" => raw_id})
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("calendar-open", %{"id" => "group-" <> raw_id}, socket) do
    with {:ok, id} <- id_param(raw_id),
         %{organization: org, branch: branch, group_rows: groups, visit: nil} <- socket.assigns,
         %{} = row <- Enum.find(groups, &(&1.session.id == id)) do
      {:noreply,
       push_patch(socket,
         to:
           RitmicaWeb.DrawerPaths.path(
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
    with %{organization: %{role: role} = org, branch: branch, visit: nil}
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
           Ritmica.Scheduling.session(
             socket.assigns.actor,
             org.id,
             branch.id,
             id,
             :personal
           ) do
      open_calendar_editor(socket, org, branch, %{"new" => "1", "personal_window" => raw})
    else
      _ ->
        {:noreply,
         socket
         |> refresh()
         |> put_result(:personal_window_unavailable)}
    end
  end

  def handle_event("calendar-open", %{"id" => raw_id}, socket) do
    with {:ok, id} <- id_param(raw_id),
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
    with %{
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
      open_calendar_editor(socket, org, branch, %{
        "new" => "1",
        "starts" => starts,
        "space_id" => to_string(id)
      })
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

    with %{organization: org, branch: branch, visit: nil, performers: people} <- socket.assigns,
         true <- GroupNavigation.can_create_schedule?(org, type),
         {:ok, id} <- id_param(performer),
         true <- Enum.any?(people, &(&1.id == id && &1.active)),
         {:ok, _} <- NaiveDateTime.from_iso8601(starts) do
      open_calendar_editor(socket, org, branch, %{
        "group_schedule" => if(type == :personal, do: "personal", else: "1"),
        "starts" => starts,
        "staff_id" => performer
      })
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("calendar-new", %{"starts" => starts, "staff_id" => performer} = slot, socket) do
    %{organization: org, branch: branch, visit: visit} = socket.assigns

    if org && org.role != :performer && branch && !visit &&
         is_binary(starts) && is_binary(performer) do
      open_calendar_editor(socket, org, branch, %{
        "new" => "1",
        "starts" => starts,
        "staff_id" => performer,
        "kind" => slot["kind"]
      })
    else
      {:noreply, refresh(socket)}
    end
  end

  def handle_event(action, _, socket) when action in ["calendar-issue", "calendar-revoke"] do
    with %{organization: %{role: :performer, id: org}, actor: actor} <- socket.assigns do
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
  def handle_info({:customer_saved, editor, id}, socket) do
    case socket.assigns do
      %{editor_id: ^editor, customer: %{client: %{id: ^id}}} = a ->
        target =
          JournalPanels.customer(
            JournalPanels.base(a),
            Map.take(a.card_params, ~w(client client_branch panel_step))
          )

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

  def handle_info(message, socket)
      when message in [:visit_changed, :workplace_access_changed, :schedule_record_changed],
      do: {:noreply, refresh(socket)}

  def handle_info(:reconcile_journal, socket) do
    schedule_reconciliation()
    {:noreply, refresh(socket)}
  end

  def handle_info({:journal_batch, org, previous, version, changes}, socket) do
    :telemetry.span([:ritmica, :notification], %{}, fn ->
      a = socket.assigns

      updated =
        if a.journal_org == org && a.branch && !a.error do
          changes = if a.journal_version && previous != a.journal_version, do: :all, else: changes

          impact =
            RitmicaWeb.JournalRelay.impact(
              changes,
              a.branch,
              a.period_start,
              period_size(a.view),
              MapSet.new(a.performers, & &1.id)
            )

          socket = assign(socket, journal_version: version)

          case impact do
            :none -> socket
            :occupancy -> refresh_occupancy(socket)
            :full -> refresh(socket)
          end
        else
          socket
        end

      {{:noreply, updated}, %{}}
    end)
  end

  def handle_info(
        {:group_schedule_created, _, %Date{} = day, count},
        %{assigns: %{params: %{"group_schedule" => kind}}} = socket
      )
      when kind in ["1", "personal"] do
    {:noreply, return_from_setup_or_saved_day(socket, day, %{groups_created: count})}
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
     return_from_setup_or_saved_day(socket, day, %{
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
     push_patch(socket, to: RitmicaWeb.DrawerPaths.visit_return(base, params), replace: true)}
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
          RitmicaWeb.DrawerPaths.path(
            base,
            :visit,
            id,
            RitmicaWeb.DrawerPaths.visit_context(params)
          ),
        else: RitmicaWeb.DrawerPaths.visit_return(base, params)

    {:noreply, push_patch(socket, to: to, replace: true)}
  end

  def handle_info({:journal_saved, id}, socket) do
    socket = assign(socket, background_key: nil)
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

  defp open_calendar_editor(socket, org, branch, options) do
    params = Map.merge(journal_params(socket.assigns), options)
    {:noreply, push_patch(socket, to: journal_path(org.id, branch.id, params))}
  end

  defp return_to_saved_day(socket, saved_day, result) do
    %{organization: org, branch: branch, day: anchor, view: view} = socket.assigns
    first = period_start(view, anchor)
    day = selected_day(to_string(saved_day), anchor)
    current_period = Date.range(first, Date.add(first, period_size(view) - 1))
    params = journal_params(socket.assigns)
    params = if day in current_period, do: params, else: Map.put(params, "day", day)

    socket
    |> assign(pending_result: result, background_key: nil)
    |> push_patch(to: journal_path(org.id, branch.id, params), replace: true)
  end

  defp return_from_setup_or_saved_day(socket, day, result) do
    %{organization: org, branch: branch, params: params} = socket.assigns

    if RitmicaWeb.SetupNavigation.active?(org, params) do
      socket
      |> put_flash(:info, gettext("Сохранено."))
      |> push_navigate(to: RitmicaWeb.SetupNavigation.path(org.id, branch.id), replace: true)
    else
      return_to_saved_day(socket, day, result)
    end
  end

  defp work_error(:access), do: gettext("Объект недоступен. Возможно, ваши права изменились.")
  defp work_error(:read), do: gettext("Не удалось загрузить данные кабинета.")

  defp work_error(:staff_profile_required),
    do:
      gettext(
        "Для работы нужна активная карточка сотрудника в доступной вам локации. Обратитесь к владельцу компании."
      )

  defp work_error(:filters), do: gettext("Проверьте фильтры журнала.")

  defp schedule_reconciliation,
    do: Process.send_after(self(), :reconcile_journal, 240_000 + :rand.uniform(120_000))

  defp refresh_occupancy(socket) do
    a = socket.assigns

    if a.live_action == :journal && a.organization.role == :owner && !a.journal_operator &&
         !a.windows_mode && !a.filters[:spaces_mode] && a.params["grouping"] != "spaces" &&
         !a.visit_drawer && !a.session_drawer && !a.new_booking && !a.customer do
      updated =
        socket
        |> assign(occupancy: {a.organization, a.branch.time_zone}, reuse_background: false)
        |> load(:journal, a.params)
        |> assign(occupancy: nil)

      if updated.assigns.error, do: refresh(socket), else: updated
    else
      refresh(socket)
    end
  rescue
    DBConnection.ConnectionError ->
      socket |> clear_context() |> assign(error: :read, occupancy: nil) |> subscribe_journal()
  end

  defp subscribe_journal(socket) do
    a = socket.assigns
    org = a.organization && a.organization.id

    if connected?(socket) && a.journal_org != org do
      assign(socket,
        journal_org: RitmicaWeb.JournalRelay.switch(a.journal_org, org),
        journal_version: nil
      )
    else
      socket
    end
  end

  defp local_patch?(old, new) do
    keys = ~w(color scale mobile_space tab history_page id record record_kind client)

    Map.take(old, keys) != Map.take(new, keys) and
      not Enum.any?(~w(window group_schedule new record_edit edit), &(old[&1] || new[&1]))
  end

  defp refresh(socket), do: refresh(socket, :reload)

  defp refresh(socket, reason) do
    with {:ok, organizations} <- Organizations.list_for_account(socket.assigns.actor) do
      socket
      |> assign(
        organizations: organizations,
        error: nil,
        reuse_background:
          reason == :patch && socket.assigns.local_patch && is_nil(socket.assigns.error)
      )
      |> load(socket.assigns.live_action, socket.assigns.params)
      |> JournalPanels.load()
      |> subscribe_journal()
    end
  rescue
    DBConnection.ConnectionError ->
      socket |> clear_context() |> assign(error: :read, occupancy: nil) |> subscribe_journal()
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

  defp visible_calendar_booking(socket, raw_id) do
    with %{organization: %{role: role}, visit: nil, rows: rows} when role in [:owner, :admin] <-
           socket.assigns,
         {:ok, id} <- id_param(raw_id),
         true <- Enum.any?(rows, &(&1.booking.id == id)) do
      {:ok, id}
    else
      _ -> {:error, :not_found}
    end
  end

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

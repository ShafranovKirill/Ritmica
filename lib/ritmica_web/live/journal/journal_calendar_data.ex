defmodule RitmicaWeb.JournalCalendarData do
  @moduledoc "Преобразует данные журнала в события календаря до группировки по пространствам."
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.JournalComponents
  alias Ritmica.Scheduling.Journal
  alias RitmicaWeb.GroupsLive

  def build(_, %{role: :performer}, _, _, _, %{windows_mode: false}, _),
    do: {:ok, nil}

  def build(
        actor,
        org,
        branch,
        day,
        view,
        filters,
        %{
          rows: rows,
          groups: groups,
          reservations: reservations,
          personal_windows: personal_windows
        }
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

  def group_display_status(session),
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

  def with_windows(nil, _, _, _), do: nil

  def with_windows(calendar, branch, slots, %{
        manual: manual,
        services: services,
        pro_schedule: pro_schedule,
        windows_mode: windows_mode,
        params: params
      }) do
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

    Map.put(calendar, :manualWindows, manual_events)
  end
end

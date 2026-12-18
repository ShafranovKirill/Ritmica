defmodule RitmicaWeb.JournalMove.MoveProposal do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  alias Ritmica.Scheduling
  alias Ritmica.Workplace
  alias Ritmica.Scheduling.JournalSync
  import RitmicaWeb.WorkplaceScope, only: [id_param: 1]

  def preview_drop(assigns, raw, performer, wall, space) do
    with {:ok, target} <- target_space(assigns, space) do
      case raw do
        "group-" <> id when is_integer(target) ->
          preview_group_drop(assigns, id, raw, performer, wall, target)

        "personal-window-" <> id when is_integer(target) ->
          preview_group_drop(assigns, id, raw, performer, wall, target)

        _ ->
          preview_booking_drop(assigns, raw, performer, wall, target)
      end
    else
      _ -> {:error, gettext("Выберите доступное пространство локации.")}
    end
  end

  defp target_space(%{spaces_mode: true, spaces: spaces}, raw) do
    with {:ok, id} <- id_param(raw),
         true <- Enum.any?(spaces, &(&1.id == id)),
         do: {:ok, id}
  end

  defp target_space(_, nil), do: {:ok, nil}
  defp target_space(_, _), do: :error

  defp preview_group_drop(assigns, raw, event_id, performer, wall, space) do
    with {:ok, id} <- id_param(raw),
         %{series_kind: kind} <- Enum.find(assigns.groups, &(&1.session.id == id)) do
      preview_session(assigns, id, event_id, kind, performer, wall, space)
    else
      _ -> {:error, gettext("Занятие недоступно. Обновите журнал и повторите перенос.")}
    end
  end

  defp preview_booking_drop(assigns, raw, performer, wall, target) do
    with {:ok, id} <- id_param(raw),
         %{booking: source} <- Enum.find(assigns.rows, &(&1.booking.id == id)) do
      if is_integer(target) and is_integer(source.session_id) do
        preview_session(assigns, source.session_id, raw, :personal, performer, wall, target)
      else
        preview(assigns, id, performer, wall, target)
      end
    else
      _ -> {:error, gettext("Запись недоступна. Обновите журнал и повторите перенос.")}
    end
  end

  def preview(assigns, id, performer, wall, space \\ nil) do
    %{actor: actor, organization: org, branch: branch, rows: rows} = assigns

    with %{booking: source} <- Enum.find(rows, &(&1.booking.id == id)),
         {:ok, %{status: :confirmed, payment_hold: false, session_id: nil} = visit} <-
           Ritmica.Bookings.visit(actor, org.id, id),
         true <- visit.branch_id == branch.id and source.revision == visit.revision,
         true <- is_nil(space) or performer == visit.performer.id,
         %{} = target <- Enum.find(assigns.performers, &(&1.id == performer)),
         {:ok, start} <- drop_time(assigns, wall),
         true <-
           performer != visit.performer.id or DateTime.compare(start, visit.starts_at) != :eq or
             (is_integer(space) and space != visit.space_id),
         true <- is_nil(space) or DateTime.after?(start, DateTime.utc_now()),
         space_only? =
           performer == visit.performer.id and DateTime.compare(start, visit.starts_at) == :eq,
         {:ok, start} <- booking_start(assigns, visit, start, performer, space_only?),
         ctx = %{branch: branch, organization: org},
         row = RitmicaWeb.JournalEntryFields.space_row(ctx, visit, start, space || visit.space_id),
         {:ok, [row]} <- RitmicaWeb.JournalEntryFields.preview_space(ctx, [row], [id]) do
      {:ok,
       %{
         id: id,
         revision: visit.revision,
         key: Workplace.random_token(),
         customer: visit.customer.name,
         customer_id: visit.customer.id,
         space_only?: space_only?,
         service: visit.service,
         original: %{
           performer: visit.performer.name,
           time: interval(visit.starts_at, visit.ends_at, branch),
           room: visit.room
         },
         target: %{
           performer: target.name,
           time: interval(start, row.ends_at, branch),
           room: room(assigns, row.space_id, visit.room)
         },
         request: %{
           branch_id: branch.id,
           service_id: visit.service_id,
           performer_id: performer,
           starts_at: start,
           space_id: row.space_id,
           admin_space_required: true,
           comment: visit.comment
         }
       }}
    else
      {:error, {:space, message}} ->
        {:error, message}

      {:ambiguous, _, _} ->
        {:error, gettext("Это время встречается дважды. Выберите смещение в редакторе визита.")}

      _ ->
        {:error, gettext("Перенос недоступен. Проверьте свободное время и услуги сотрудника.")}
    end
  end

  defp booking_start(_, _, start, _, true), do: {:ok, start}

  defp booking_start(assigns, visit, start, performer, false) do
    %{actor: actor, organization: org, branch: branch} = assigns

    with {:ok, %{slots: slots}} <-
           Scheduling.reschedule_availability(
             actor,
             org.id,
             branch.id,
             visit.id,
             DateTime.to_date(start),
             performer
           ),
         %{starts_at: selected} <-
           Enum.find(slots, &(DateTime.compare(&1.starts_at, start) == :eq)) do
      {:ok, selected}
    end
  end

  defp preview_session(assigns, id, event_id, kind, performer, wall, space) do
    %{actor: actor, organization: org, branch: branch} = assigns

    with {:ok, details} <- Ritmica.Scheduling.session(actor, org.id, branch.id, id, kind),
         %{performer_id: ^performer, cancelled_at: nil, attendance_closed_at: nil} = session <-
           details.session,
         false <- details.closing?,
         {:ok, start} <- drop_time(assigns, wall),
         now = DateTime.utc_now(),
         true <- DateTime.after?(session.starts_at, now) and DateTime.after?(start, now),
         true <- space != session.space_id or DateTime.compare(start, session.starts_at) != :eq,
         finish =
           DateTime.add(
             start,
             DateTime.diff(session.ends_at, session.starts_at, :microsecond),
             :microsecond
           ),
         {:ok, ^space} <-
           Ritmica.Scheduling.preview_session(
             actor,
             org.id,
             branch.id,
             id,
             session.capacity,
             start,
             finish,
             space,
             kind
           ) do
      bookings =
        for %{booking: b} <- details.participants, b.status in [:confirmed, :completed], do: b

      {:ok,
       %{
         id: event_id,
         session_id: id,
         kind: kind,
         branch_id: branch.id,
         capacity: session.capacity,
         revision: JournalSync.session_revision(session, bookings),
         key: Workplace.random_token(),
         customer: nil,
         service: details.service,
         original: %{
           performer: details.trainer,
           time: interval(session.starts_at, session.ends_at, branch),
           room: session.room
         },
         target: %{
           performer: details.trainer,
           time: interval(start, finish, branch),
           room: room(assigns, space, nil)
         },
         starts_at: start,
         edits: %{ends_at: finish, space_id: space}
       }}
    else
      {:error, {:space, message}} -> {:error, message}
      _ -> {:error, gettext("Перенос недоступен. Проверьте расписание занятия и сотрудника.")}
    end
  end

  defp drop_time(assigns, wall) do
    with {:ok, naive} <- NaiveDateTime.from_iso8601(wall),
         day = NaiveDateTime.to_date(naive),
         true <-
           day in Date.range(
             assigns.period_start,
             Date.add(assigns.period_start, if(assigns.view == "week", do: 6, else: 0))
           ) do
      DateTime.from_naive(naive, assigns.branch.time_zone)
    end
  end

  defp room(assigns, id, fallback) do
    Enum.find_value(assigns[:spaces] || [], fallback, &if(&1.id == id, do: &1.name))
  end

  defp interval(first, last, branch) do
    first = DateTime.shift_zone!(first, branch.time_zone)
    last = DateTime.shift_zone!(last, branch.time_zone)

    finish =
      if DateTime.to_date(first) == DateTime.to_date(last), do: "%H:%M", else: "%d.%m.%Y %H:%M"

    Calendar.strftime(first, "%d.%m.%Y %H:%M") <> "–" <> Calendar.strftime(last, finish)
  end
end

defmodule Ritmica.Scheduling.AttendanceSheet do
  @moduledoc "Closing a group attendance sheet and auditing subsequent corrections."
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Ritmica.{Access, Audit, Permissions, Repo}
  alias Ritmica.Scheduling.{Booking, Event, Session}

  def close(actor, org, id) do
    Access.run_in_block(
      actor,
      org,
      :attendance,
      :group_classes,
      fn member ->
        with :ok <- Permissions.staff_manager(member),
             {:ok, _} <- Ritmica.Scheduling.SeriesCommands.note_target(member, :session, id),
             [session] <- Session.lock_many(org, [id]) do
          close_session(session, actor)
        else
          [] -> {:error, :not_found}
          error -> error
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  def correct(actor, org, session_id, booking_id, revision, attendance, reason)
      when is_integer(booking_id) and is_integer(revision) and
             attendance in [:waiting, :arrived] and is_binary(reason) and byte_size(reason) <= 500 do
    Access.run_in_block(
      actor,
      org,
      :attendance,
      :group_classes,
      fn member ->
        reason = String.trim(reason)

        with :ok <- Permissions.staff_manager(member),
             true <- reason != "",
             {:ok, _} <-
               Ritmica.Scheduling.SeriesCommands.note_target(member, :session, session_id),
             [%{cancelled_at: nil, attendance_closed_at: closed}] when not is_nil(closed) <-
               Session.lock_many(org, [session_id]),
             {:ok, booking} <- locked_booking(org, session_id, booking_id),
             true <- booking.revision == revision do
          update_attendance(booking, actor, attendance, reason)
        else
          false -> {:error, :stale_selection}
          [_] -> {:error, :invalid_transition}
          [] -> {:error, :not_found}
          error -> error
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  def correct(_, _, _, _, _, _, _), do: {:error, :invalid_input}

  defp locked_booking(org, session_id, id) do
    from(b in Booking,
      where:
        b.organization_id == ^org and b.session_id == ^session_id and b.id == ^id and
          b.status in [:confirmed, :completed] and not b.payment_hold,
      lock: "FOR UPDATE"
    )
    |> Repo.one()
    |> Access.found()
  end

  defp update_attendance(%{attendance: attendance} = booking, _, attendance, _),
    do: {:ok, booking}

  defp update_attendance(booking, actor, attendance, reason) do
    with {:ok, saved} <-
           Repo.update(
             change(booking,
               attendance: attendance,
               attendance_actor_id: actor,
               attendance_changed_at: DateTime.utc_now()
             )
           ),
         {:ok, _} <-
           Event.record_edit(
             saved,
             actor,
             :attendance_changed,
             %{"previous" => to_string(booking.attendance), "current" => to_string(attendance)},
             reason
           ) do
      {:ok, saved}
    end
  end

  defp close_session(%{attendance_closed_at: at} = session, _) when not is_nil(at),
    do: {:ok, session}

  defp close_session(session, actor) do
    now = DateTime.utc_now()

    if is_nil(session.cancelled_at) and not DateTime.before?(now, session.ends_at) and
         session.capacity > 0 and
         not Ritmica.ShiftCancellations.Closing.session_closing?(session.id) do
      with {:ok, saved} <-
             Repo.update(
               change(session, attendance_closed_at: now, attendance_capacity: session.capacity)
             ),
           {:ok, _} <-
             Audit.record(
               actor,
               session.organization_id,
               "class_session.attendance_closed",
               session.id
             ) do
        {:ok, saved}
      end
    else
      {:error, :invalid_transition}
    end
  end
end

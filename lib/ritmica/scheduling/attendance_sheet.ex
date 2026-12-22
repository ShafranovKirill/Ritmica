defmodule Ritmica.Scheduling.AttendanceSheet do
  @moduledoc "Attendance corrections for finished group sessions."
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Ritmica.{Access, Permissions, Repo}
  alias Ritmica.Scheduling.{Booking, Event, Series, Session}

  # Before the end, waiting is a pending RSVP. Only an explicit correction
  # recorded after the session can mark an absence (including legacy sheets).
  def result(booking, session) do
    if booking.attendance == :waiting && booking.attendance_changed_at &&
         not DateTime.before?(booking.attendance_changed_at, session.ends_at),
       do: :absent,
       else: :arrived
  end

  def correct(actor, org, session_id, booking_id, revision, attendance, reason)
      when is_integer(booking_id) and is_integer(revision) and
             attendance in [:absent, :arrived] and is_binary(reason) and byte_size(reason) <= 500 do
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
             [%{cancelled_at: nil} = session] <- Session.lock_many(org, [session_id]),
             :ok <- finished_group(session),
             {:ok, booking} <- locked_booking(org, session_id, booking_id),
             true <- booking.revision == revision do
          update_attendance(booking, actor, attendance, reason, result(booking, session))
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

  defp finished_group(session) do
    if not DateTime.before?(DateTime.utc_now(), session.ends_at) and
         Repo.exists?(from(s in Series, where: s.id == ^session.series_id and s.kind == :group)) and
         not Ritmica.ShiftCancellations.Closing.session_closing?(session.id),
       do: :ok,
       else: {:error, :invalid_transition}
  end

  defp update_attendance(booking, _, attendance, _, previous)
       when attendance == previous,
       do: {:ok, booking}

  defp update_attendance(booking, actor, attendance, reason, previous) do
    with {:ok, saved} <-
           Repo.update(
             change(booking,
               revision: booking.revision + 1,
               attendance: if(attendance == :absent, do: :waiting, else: :arrived),
               attendance_actor_id: actor,
               attendance_changed_at: DateTime.utc_now()
             )
           ),
         {:ok, _} <-
           Event.record_edit(
             saved,
             actor,
             :attendance_changed,
             %{
               "previous" => to_string(previous),
               "current" => to_string(attendance)
             },
             reason
           ) do
      {:ok, saved}
    end
  end
end

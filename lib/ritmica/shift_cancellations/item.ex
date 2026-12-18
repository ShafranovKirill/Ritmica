defmodule Ritmica.ShiftCancellations.Item do
  @moduledoc "Apply one confirmed cancellation inside the execution transaction."
  import Ecto.Changeset
  import Ecto.Query
  import Ritmica.Scheduling.BookingTransition, only: [funding_transition: 5]
  import Ritmica.Scheduling.BookingScope, only: [identity: 1]
  alias Ritmica.{Audit, Payments, Repo}
  alias Ritmica.Scheduling.{Booking, Event, Occupancy, Projection, Scope, Session}

  defp cancel_session_bookings(_, %Session{cancelled_at: timestamp}, _)
       when not is_nil(timestamp),
       do: {:error, :invalid_transition}

  defp cancel_session_bookings(member, session, reason) do
    org = member.organization_id

    with {:ok, _} <- Scope.branch(member, org, session.branch_id),
         [session] <- Session.lock_many(org, [session.id]),
         {:ok, _} <- Repo.update(change(session, cancelled_at: DateTime.utc_now())),
         :ok <- Payments.release_session_holds(org, session.id) do
      bookings =
        Repo.all(
          from(b in Booking,
            where:
              b.organization_id == ^org and b.session_id == ^session.id and b.status == :confirmed and
                not b.payment_hold,
            order_by: b.id,
            lock: "FOR NO KEY UPDATE"
          )
        )

      cancelled =
        Enum.reduce_while(bookings, {:ok, []}, fn booking, {:ok, ids} ->
          with {:ok, _} <- Repo.update(change(booking, status: :cancelled)),
               :ok <- funding_transition(booking, :cancelled, :studio, member.account_id, reason),
               {:ok, _} <- Event.record(booking, identity(member), :cancelled, reason) do
            {:cont, {:ok, [booking.id | ids]}}
          else
            error -> {:halt, error}
          end
        end)

      with {:ok, ids} <- cancelled,
           :ok <- Projection.invalidate_spans([Occupancy.release(session.occupancy_id)]),
           {:ok, _} <- Audit.record(member.account_id, org, "class_session.cancelled", session.id) do
        {:ok, Enum.reverse(ids)}
      end
    end
  end

  @doc false
  def cancel_shift_item(row, %{session_id: id}, member) when is_integer(id) do
    session =
      Repo.get_by!(Session,
        organization_id: row.organization_id,
        branch_id: row.branch_id,
        id: id
      )

    if session.cancelled_at do
      :ok
    else
      with {:ok, _} <- cancel_session_bookings(member, session, row.reason || "shift_cancelled"),
           do: :ok
    end
  end

  def cancel_shift_item(row, %{booking_id: id}, _member) do
    booking =
      Repo.one!(
        from(b in Booking,
          where:
            b.organization_id == ^row.organization_id and b.branch_id == ^row.branch_id and
              b.id == ^id,
          lock: "FOR NO KEY UPDATE"
        )
      )

    case booking do
      %Booking{status: :confirmed, payment_hold: true} ->
        {_, attempt} = Payments.allocation(booking.id)
        with {:ok, _} <- Payments.release(attempt, DateTime.utc_now()), do: :ok

      %Booking{status: :confirmed} ->
        with {:ok, _} <- Repo.update(change(booking, status: :cancelled)),
             :ok <-
               funding_transition(booking, :cancelled, :studio, row.actor_id, "shift_cancelled"),
             :ok <- Projection.invalidate_spans([Occupancy.release(booking.occupancy_id)]),
             {:ok, _} <-
               Event.record(booking, {:staff, row.actor_id}, :cancelled, "shift_cancelled"),
             do: :ok

      _ ->
        :ok
    end
  end
end

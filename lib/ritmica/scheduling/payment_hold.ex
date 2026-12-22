defmodule Ritmica.Scheduling.PaymentHold do
  @moduledoc false

  import Ecto.Changeset, only: [change: 2]
  import Ecto.Query

  alias Ritmica.Repo
  alias Ritmica.Scheduling.{Booking, Event, Occupancy, Projection, Session}

  def finish(booking_ids, action) do
    bookings =
      Repo.all(
        from(b in Booking,
          where: b.id in ^booking_ids and b.payment_hold,
          order_by: b.id,
          lock: "FOR NO KEY UPDATE"
        )
      )

    Projection.batch(fn ->
      Enum.reduce_while(bookings, :ok, fn booking, :ok ->
        case finish_hold(booking, action) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    end)
  end

  defp finish_hold(booking, :confirm) do
    with {:ok, booking} <- Repo.update(change(booking, payment_hold: false)),
         {:ok, _} <- Event.record(booking, {booking.source, booking.actor_id}, :confirmed),
         do: :ok
  end

  defp finish_hold(booking, :release) do
    with {:ok, _} <- Repo.update(change(booking, payment_hold: false, status: :cancelled)) do
      span =
        if booking.session_id,
          do: Occupancy.unchanged(Repo.get!(Session, booking.session_id).occupancy_id),
          else: Occupancy.release(booking.occupancy_id)

      Projection.invalidate_spans([span])
    end
  end
end

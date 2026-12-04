defmodule Ritmica.Scheduling.Event do
  @moduledoc "Durable booking history and event source for downstream delivery."
  use Ecto.Schema

  alias Ritmica.{Analytics, Notifications, Repo}

  schema "booking_events" do
    field(:organization_id, :id)
    field(:booking_id, :id)
    field(:related_booking_id, :id)
    field(:actor_id, :id)
    field(:actor_name, :string, virtual: true)
    field(:initiative, Ecto.Enum, values: [:staff, :guest, :customer])

    field(:kind, Ecto.Enum,
      values: [
        :confirmed,
        :cancelled,
        :completed,
        :no_show,
        :rescheduled,
        :comment_changed,
        :attendance_changed,
        :attendance_corrected,
        :refund_started,
        :refund_completed
      ]
    )

    field(:reason, :string, redact: true)
    field(:change, :map, redact: true)
    field(:refund_id, :id)
    field(:refund_amount_minor, :integer)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def record_edit(booking, actor, kind, details, reason \\ nil) do
    Repo.insert(
      %__MODULE__{
        organization_id: booking.organization_id,
        booking_id: booking.id,
        actor_id: actor,
        initiative: :staff,
        kind: kind,
        reason: reason,
        change: details
      },
      log: false
    )
  end

  def record(
        booking,
        {initiative, actor},
        kind,
        reason \\ nil,
        related_id \\ nil,
        refund_id \\ nil,
        refund_amount_minor \\ nil
      ) do
    with {:ok, event} <-
           Repo.insert(%__MODULE__{
             organization_id: booking.organization_id,
             booking_id: booking.id,
             related_booking_id: related_id,
             actor_id: actor,
             initiative: initiative,
             kind: kind,
             reason: reason,
             refund_id: refund_id,
             refund_amount_minor: refund_amount_minor
           }),
         {:ok, _} <- Notifications.record(event, booking) do
      Analytics.record(event)
    end
  end
end

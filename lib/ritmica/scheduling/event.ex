defmodule Ritmica.Scheduling.Event do
  @moduledoc "Durable booking history and event source for downstream delivery."
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.{Notifications, Repo}
  alias Ritmica.Analytics.Conversions

  schema "booking_events" do
    field(:organization_id, :id)
    field(:booking_id, :id)
    field(:related_booking_id, :id)
    field(:actor_id, :id)
    field(:actor_name, :string, virtual: true)
    field(:history_actor_id, :id, load_in_query: false)
    field(:history_operation, :string, load_in_query: false)
    field(:audit_changes, :map, default: %{})
    field(:audit_actor_id, :id)
    field(:audit_initiator, :string)
    field(:initiative, Ecto.Enum, values: [:staff, :guest, :customer])

    field(:kind, Ecto.Enum,
      values: [
        :confirmed,
        :cancelled,
        :completed,
        :no_show,
        :rescheduled,
        :comment_changed,
        :comment_undone,
        :details_changed,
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
        change: Map.put(details, "snapshot", snapshot(booking, kind))
      },
      log: false
    )
  end

  def group_moved(previous, booking, actor, reason \\ "group_moved") do
    with {:ok, event} <-
           Repo.insert(%__MODULE__{
             organization_id: booking.organization_id,
             booking_id: booking.id,
             related_booking_id: booking.id,
             actor_id: actor,
             initiative: :staff,
             kind: :rescheduled,
             reason: reason,
             change: %{
               "previous_start" => DateTime.to_iso8601(previous.starts_at),
               "previous_performer" => previous.terms["performer_name"],
               "snapshot" => snapshot(booking, :confirmed)
             }
           }),
         {:ok, _} <- Notifications.record(event, booking),
         do: Conversions.record(event)
  end

  def record_reschedule(original, replacement, identity) do
    with {:ok, event} <-
           record(original, identity, :rescheduled, "rescheduled", replacement.id) do
      # The trigger sees the original booking. Record what the replacement applied.
      changes =
        for field <- [:space_id, :starts_at, :ends_at],
            Map.fetch!(original, field) != Map.fetch!(replacement, field),
            into: %{} do
          {Atom.to_string(field), %{"after" => Map.fetch!(replacement, field)}}
        end

      if map_size(changes) > 0 do
        {1, _} =
          Repo.update_all(
            from(e in __MODULE__,
              where: e.id == ^event.id and e.organization_id == ^original.organization_id,
              update: [
                set: [
                  audit_changes: fragment("? || ?::jsonb", e.audit_changes, type(^changes, :map))
                ]
              ]
            ),
            []
          )
      end

      :ok
    end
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
             change: %{"snapshot" => snapshot(booking, kind)},
             reason: reason,
             refund_id: refund_id,
             refund_amount_minor: refund_amount_minor
           }),
         {:ok, _} <- Notifications.record(event, booking) do
      Conversions.record(event)
    end
  end

  defp snapshot(booking, kind) do
    status =
      case kind do
        :rescheduled -> :cancelled
        state when state in [:confirmed, :cancelled, :no_show, :completed] -> state
        _ -> booking.status
      end

    attendance =
      case status do
        :confirmed -> booking.attendance
        :completed -> :arrived
        other -> other
      end

    %{
      "starts_at" => DateTime.to_iso8601(booking.starts_at),
      "space_id" => booking.space_id,
      "duration_minutes" => DateTime.diff(booking.ends_at, booking.starts_at, :minute),
      "performer_id" => booking.performer_id || booking.terms["performer_id"],
      "performer_name" => booking.terms["performer_name"],
      "attendance" => to_string(attendance),
      "status" => to_string(status)
    }
  end
end

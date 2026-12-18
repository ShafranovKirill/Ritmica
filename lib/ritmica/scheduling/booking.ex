defmodule Ritmica.Scheduling.Booking do
  use Ecto.Schema

  @statuses [:confirmed, :cancelled, :completed, :no_show]
  def statuses, do: @statuses

  schema "bookings" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:service_id, :id)
    field(:customer_id, :id)
    belongs_to(:space, Ritmica.Scheduling.Directory.Space)
    field(:room, :string, virtual: true)
    field(:performer_id, :id)
    field(:session_id, :id)
    field(:seats, :integer, default: 1)
    field(:occupancy_id, :id)
    field(:rescheduled_from_id, :id)
    field(:actor_id, :id)
    field(:source, Ecto.Enum, values: [:staff, :guest, :customer])
    field(:status, Ecto.Enum, values: @statuses, default: :confirmed)
    field(:payment_hold, :boolean, default: false)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:price_minor, :integer)
    field(:currency, :string)
    field(:terms, :map)
    field(:editor_fields, :map, default: %{}, redact: true)
    field(:comment, :string, redact: true)
    field(:revision, :integer, read_after_writes: true, default: 1)
    field(:attendance, Ecto.Enum, values: [:waiting, :acknowledged, :arrived], default: :waiting)
    field(:attendance_actor_id, :id)
    field(:attendance_changed_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Scheduling.Session do
  use Ecto.Schema
  import Ecto.Query
  alias Ritmica.Repo

  schema "class_sessions" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:service_id, :id)
    field(:series_id, :id)
    field(:performer_id, :id)
    field(:occupancy_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:buffer_before_minutes, :integer)
    field(:buffer_after_minutes, :integer)
    field(:capacity, :integer)
    belongs_to(:space, Ritmica.Scheduling.Directory.Space)
    field(:room, :string, virtual: true)
    field(:public_booking_mode, Ecto.Enum, values: [:online, :phone, :hidden], default: :online)
    field(:attendance_closed_at, :utc_datetime_usec)
    field(:attendance_capacity, :integer)
    field(:cancelled_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec)
  end

  def with_seat_count(query) do
    from(s in query,
      left_join: b in Ritmica.Scheduling.Booking,
      on: b.session_id == s.id and b.status in [:confirmed, :completed],
      group_by: s.id,
      order_by: [s.starts_at, s.id],
      select: {s, coalesce(sum(b.seats), 0)}
    )
  end

  def lock_many(organization_id, ids) do
    Repo.all(
      from(s in __MODULE__,
        where: s.organization_id == ^organization_id and s.id in ^ids,
        order_by: s.id,
        lock: "FOR NO KEY UPDATE"
      )
    )
  end
end

defmodule Ritmica.Publication.Sources.Branch do
  @moduledoc "Read-only branches fields for Publication."
  use Ecto.Schema

  schema "branches" do
    field(:organization_id, :id)
  end
end

defmodule Ritmica.Publication.Sources.Booking do
  @moduledoc "Read-only bookings fields for Publication."
  use Ecto.Schema

  schema "bookings" do
    field(:organization_id, :id)
    field(:terms, :map)
    field(:rescheduled_from_id, :id)
    field(:session_id, :id)
  end
end

defmodule Ritmica.Publication.Sources.Event do
  @moduledoc "Read-only booking_events fields for Publication."
  use Ecto.Schema

  schema "booking_events" do
    field(:organization_id, :id)
    field(:booking_id, :id)
    field(:kind, Ecto.Enum, values: [:confirmed, :rescheduled, :cancelled])
    field(:inserted_at, :utc_datetime_usec)
  end
end

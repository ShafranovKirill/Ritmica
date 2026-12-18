defmodule Ritmica.PublicBooking.Branch do
  @moduledoc "Read-only branches projection for PublicBooking."
  use Ecto.Schema

  schema "branches" do
    field(:organization_id, :id)
    field(:time_zone, :string)
    field(:booking_notice_minutes, :integer)
    field(:booking_horizon_days, :integer)
    field(:cancellation_notice_minutes, :integer)
  end
end

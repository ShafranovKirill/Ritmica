defmodule Ritmica.Access.Branch do
  @moduledoc "Location details available to callers after applying membership grants."
  use Ecto.Schema

  schema "branches" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:time_zone, :string)
    field(:address, :string)
    field(:phone, :string)
    field(:schedule_mode, Ecto.Enum, values: [:master, :pro], virtual: true)
    field(:opening_hours, :map, load_in_query: false)
    field(:active_space_count, :integer, virtual: true, default: 0)
    field(:default, :boolean, default: false)
    field(:booking_step_minutes, :integer, default: 15)
    field(:booking_horizon_days, :integer, default: 60)
    field(:booking_notice_minutes, :integer, default: 0)
    field(:cancellation_notice_minutes, :integer, default: 0)
    timestamps(type: :utc_datetime_usec)
  end
end

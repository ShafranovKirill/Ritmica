defmodule Ritmica.Registries.Growth.Connection do
  @moduledoc "Read-only analytics_connections fields for Visits."
  use Ecto.Schema

  schema "analytics_connections" do
    field(:organization_id, :id)
    field(:counter_id, :integer)
    field(:time_zone, :string)
    field(:currency, :string)
    field(:active, :boolean)
    field(:inserted_at, :utc_datetime_usec)
  end
end

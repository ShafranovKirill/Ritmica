defmodule Ritmica.Scheduling.Series do
  use Ecto.Schema

  schema "class_series" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:service_id, :id)
    field(:name, :string)
    field(:kind, Ecto.Enum, values: [:group, :personal], default: :group)
    field(:comment, :string)
    timestamps(type: :utc_datetime_usec)
  end
end

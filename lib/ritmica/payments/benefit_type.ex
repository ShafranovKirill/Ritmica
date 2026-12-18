defmodule Ritmica.BenefitTypes.Type do
  @moduledoc false
  use Ecto.Schema

  schema "benefit_types" do
    field(:owner_branch_id, :id)
    field(:disabled_branch_ids, {:array, :id})
    field(:branch_visible, :boolean, virtual: true, default: true)
    field(:organization_id, :id)
    field(:branch_ids, {:array, :id}, default: [])
    field(:kind, Ecto.Enum, values: [:pass, :certificate])
    field(:name, :string)
    field(:price_minor, :integer)
    field(:nominal_minor, :integer)
    field(:currency, :string)
    field(:terms, :map)
    timestamps(type: :utc_datetime_usec)
  end
end

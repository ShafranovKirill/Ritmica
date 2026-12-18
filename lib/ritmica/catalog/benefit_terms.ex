defmodule Ritmica.Catalog.BenefitTerms do
  @moduledoc "Read-only benefit_types fields for Catalog."
  use Ecto.Schema

  schema "benefit_types" do
    field(:organization_id, :id)
    field(:owner_branch_id, :id)
    field(:branch_ids, {:array, :id})
    field(:disabled_branch_ids, {:array, :id})
    field(:kind, Ecto.Enum, values: [:pass, :certificate])
    field(:terms, :map)
  end
end

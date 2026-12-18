defmodule Ritmica.Payments.ProductChanges.Service do
  @moduledoc "Read-only services fields for Money."
  use Ecto.Schema

  schema "services" do
    field(:organization_id, :id)
    field(:owner_branch_id, :id)
    field(:unified, :boolean)
  end
end

defmodule Ritmica.Payments.ProductChanges.Branch do
  @moduledoc "Read-only branches fields for Money."
  use Ecto.Schema

  schema "branches" do
    field(:organization_id, :id)
  end
end

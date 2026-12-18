defmodule Ritmica.DataExchange.Space do
  @moduledoc "Read-only branch_spaces projection for DataExchange."
  use Ecto.Schema

  schema "branch_spaces" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:name, :string)
  end
end

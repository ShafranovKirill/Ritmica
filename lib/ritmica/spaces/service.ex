defmodule Ritmica.Spaces.Service do
  use Ecto.Schema

  @primary_key false
  schema "branch_space_services" do
    field(:organization_id, :id, primary_key: true)
    field(:branch_id, :id, primary_key: true)
    field(:space_id, :id, primary_key: true)
    field(:service_id, :id, primary_key: true)
  end
end

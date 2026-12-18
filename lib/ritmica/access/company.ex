defmodule Ritmica.Access.Company do
  @moduledoc "Read-only organizations fields for Access."
  use Ecto.Schema
  @schema_prefix "public"
  schema "organizations" do
    field(:mode, Ecto.Enum, values: [:master, :pro])
    field(:role_policies, :map)
    field(:name, :string)
    field(:slug, :string)
    field(:primary_form_id, :id)
    field(:catalog_public, :boolean)
    field(:enabled_blocks, {:array, Ecto.Enum}, values: Ritmica.BlockKeys.block_keys())
  end
end

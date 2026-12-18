defmodule Ritmica.Organizations.SetupSources.Company do
  @moduledoc "Read-only fields for Setup."
  use Ecto.Schema
  @schema_prefix "public"
  schema "organizations" do
    field(:name, :string)
  end
end

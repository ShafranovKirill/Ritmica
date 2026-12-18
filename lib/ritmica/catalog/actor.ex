defmodule Ritmica.Catalog.Actor do
  @moduledoc "Read-only fields for Catalog."
  use Ecto.Schema
  @schema_prefix "public"
  schema "accounts" do
    field(:name, :string)
  end
end

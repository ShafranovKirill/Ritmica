defmodule Ritmica.Scheduling.Directory.Author do
  @moduledoc "Read-only accounts fields for Visits."
  use Ecto.Schema
  @schema_prefix "public"
  schema "accounts" do
    field(:name, :string)
  end
end

defmodule RelationInventory do
  @moduledoc false
  def production!(config) do
    entries = Keyword.drop(config, [:sample, :links])

    unless Enum.sort(Keyword.keys(entries)) == [:catalog, :crm, :spaces],
      do: raise(ArgumentError, "missing or unexpected owner directory")

    entries
  end
end

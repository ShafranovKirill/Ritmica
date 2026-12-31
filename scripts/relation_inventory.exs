defmodule RelationInventory do
  @moduledoc false
  def production!(config) do
    entries = Keyword.drop(config, [:sample, :links])

    unless Enum.sort(Keyword.keys(entries)) == [
             :access,
             :catalog,
             :crm,
             :customers,
             :identity,
             :organizations,
             :setup,
             :spaces
           ],
           do: raise(ArgumentError, "missing or unexpected owner directory")

    entries
  end
end

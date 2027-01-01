defmodule RelationInventory do
  @moduledoc false
  def production!(config) do
    entries = Keyword.drop(config, [:sample, :links])

    unless Enum.sort(Keyword.keys(entries)) == [
             :access,
             :audit,
             :campaigns,
             :catalog,
             :crm,
             :customers,
             :delivery,
             :identity,
             :money,
             :network,
             :operations,
             :organizations,
             :public,
             :publication,
             :reports,
             :setup,
             :spaces,
             :visit_data,
             :visits
           ],
           do: raise(ArgumentError, "missing or unexpected owner directory")

    entries
  end
end

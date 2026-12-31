defmodule Ritmica.Registries.Growth do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Registries.Growth.Connection
  alias Ritmica.Registries.Growth.Campaign
  alias Ritmica.Registries.Growth.Segment

  def query(member, :segments, _, _) do
    from(s in Segment,
      where: s.organization_id == ^member.organization_id,
      select: map(s, [:id, :name])
    )
  end

  def query(member, :campaigns, _, _) do
    from(c in Campaign,
      where:
        c.organization_id == ^member.organization_id and
          (is_nil(c.scenario) or not is_nil(c.rule_id)),
      select: map(c, [:id, :segment_id, :channel, :inserted_at])
    )
  end

  def query(member, :advertising, _, status) do
    query =
      from(c in Connection,
        where: c.organization_id == ^member.organization_id,
        select: map(c, [:id, :counter_id, :time_zone, :currency, :active, :inserted_at])
      )

    if status, do: where(query, [c], c.active == ^(status == :active)), else: query
  end
end

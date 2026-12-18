defmodule Ritmica.Customers.ReportLinks do
  @moduledoc "Organization-local identity and branch keys for aggregation without customer contacts."
  import Ecto.Query
  alias Ritmica.Customers.Customer

  def for_organization(org) when is_integer(org) do
    from(c in Customer,
      where: c.organization_id == ^org,
      select: map(c, [:id, :organization_id, :branch_id, :person_id])
    )
  end

  def registrations(b, l, r) do
    Ritmica.Repo.all(
      from(c in Customer,
        where:
          c.organization_id == ^b.organization_id and c.branch_id == ^b.id and
            c.inserted_at >= ^l and c.inserted_at < ^r,
        select: {c.person_id, c.inserted_at}
      )
    )
  end
end

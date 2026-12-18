defmodule Ritmica.Catalog.BranchScope do
  @moduledoc false
  import Ecto.Query

  def visible(Ritmica.Catalog.Category = table, branch) do
    from(r in table,
      where:
        r.unified or r.owner_branch_id == ^branch or
          (is_nil(r.owner_branch_id) and (r.branch_ids == [] or ^branch in r.branch_ids))
    )
  end

  def visible(query, branch) do
    from(r in query,
      where:
        r.owner_branch_id == ^branch or
          (is_nil(r.owner_branch_id) and (r.branch_ids == [] or ^branch in r.branch_ids))
    )
  end
end

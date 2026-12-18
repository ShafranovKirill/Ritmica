defmodule Ritmica.Catalog.ProductScope do
  @moduledoc false
  import Ecto.Query

  def directory(query, b) do
    from(t in query,
      where:
        t.owner_branch_id == ^b or
          (is_nil(t.owner_branch_id) and
             (not is_nil(t.disabled_branch_ids) or t.branch_ids == [] or ^b in t.branch_ids)),
      select_merge: %{
        branch_visible: is_nil(t.disabled_branch_ids) or ^b not in t.disabled_branch_ids
      }
    )
  end

  def available(query, b) do
    from(t in query,
      where:
        (t.owner_branch_id == ^b and
           (is_nil(t.disabled_branch_ids) or ^b not in t.disabled_branch_ids)) or
          (is_nil(t.owner_branch_id) and
             ((is_nil(t.disabled_branch_ids) and (t.branch_ids == [] or ^b in t.branch_ids)) or
                ^b not in t.disabled_branch_ids))
    )
  end
end

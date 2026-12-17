defmodule Ritmica.Catalog.BranchScope do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Repo}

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

  def targets(member, nil, ids) when is_list(ids) do
    ids = Enum.uniq(ids)
    allowed = Repo.all(from(b in Access.branches(member), select: b.id))

    if Enum.all?(ids, &(&1 in allowed)),
      do: {:ok, Enum.sort(ids)},
      else: {:error, :invalid_selection}
  end

  def targets(member, branch, _) when is_integer(branch) do
    with {:ok, _} <- Access.branch(member, branch), do: {:ok, [branch]}
  end

  def form_ids(params) do
    List.wrap(params["locations"])
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&RitmicaWeb.AdminFields.id/1)
  end
end

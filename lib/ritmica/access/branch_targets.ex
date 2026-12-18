defmodule Ritmica.Access.BranchTargets do
  @moduledoc "Resolve shared or local targets under the current membership."
  import Ecto.Query
  alias Ritmica.{Access, Repo}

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
end

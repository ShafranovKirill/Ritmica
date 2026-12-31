defmodule Ritmica.Access.BranchTargets do
  @moduledoc "Resolve shared or local targets under the current membership."
  import Ecto.Query
  alias Ritmica.{Access, Repo}

  def targets(member, nil, ids) when is_list(ids) do
    ids = Enum.uniq(ids)
    allowed = Repo.all(from(b in Access.branches(member), select: b.id))

    with :ok <- verify(member, allowed),
         visible = MapSet.new(allowed),
         true <- Enum.all?(ids, &MapSet.member?(visible, &1)) do
      {:ok, Enum.sort(ids)}
    else
      false -> {:error, :invalid_selection}
      error -> error
    end
  end

  def targets(member, branch, _) when is_integer(branch) do
    with {:ok, _} <- Access.branch(member, branch), do: {:ok, [branch]}
  end

  defp verify(member, ids) do
    if Ritmica.RelationRead.enabled?(:d) do
      Ritmica.RelationRead.grouped(
        Access.RelationDirectory,
        {:access, :allowed_locations},
        {:account, member.account_id},
        Enum.map(ids, &{:location, &1})
      )
    else
      :ok
    end
  end
end

defmodule Ritmica.Blocks do
  @moduledoc """
  Admission for new operations in an optional block. The callback persists the
  primary operation and any Oban jobs in the same transaction. Workers continue
  from the persisted operation ID and apply their domain's retry rules.
  """
  import Ecto.Query

  alias Ritmica.Access.Company, as: Organization
  alias Ritmica.Repo

  @keys Ritmica.BlockKeys.block_keys()

  def with_enabled(organization_id, block, fun)
      when block in @keys and is_integer(organization_id) do
    Ritmica.OrganizationStorage.run(organization_id, fn ->
      with :ok <- check_enabled(organization_id, block, "FOR SHARE"), do: fun.()
    end)
  end

  @doc false
  def check_enabled(organization_id, block, lock) do
    case lock_organization(organization_id, lock) do
      %Organization{enabled_blocks: blocks} ->
        if block in blocks, do: :ok, else: {:error, :block_disabled}

      nil ->
        {:error, :not_found}
    end
  end

  @doc false
  def enabled?(organization_id, block) do
    case Repo.get(Organization, organization_id) do
      %Organization{enabled_blocks: blocks} -> block in blocks
      nil -> false
    end
  end

  @doc false
  def lock_organization(organization_id, "FOR SHARE"),
    do: Repo.one(from(o in Organization, where: o.id == ^organization_id, lock: "FOR SHARE"))

  def lock_organization(organization_id, "FOR NO KEY UPDATE"),
    do:
      Repo.one(
        from(o in Organization, where: o.id == ^organization_id, lock: "FOR NO KEY UPDATE")
      )
end

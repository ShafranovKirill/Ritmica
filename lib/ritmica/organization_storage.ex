defmodule Ritmica.OrganizationStorage do
  @moduledoc """
  Resolves the organization route inside the transaction that uses it.

  Entry points pass an authenticated account or an org ID resolved from a trusted
  job or external binding. A context is local to the supplied callback.
  """

  import Ecto.Query

  alias Ritmica.{Access, Audit, Repo}

  @opaque t :: %__MODULE__{organization_id: pos_integer(), source: :legacy | :studio}
  @enforce_keys [:organization_id, :source]
  defstruct [:organization_id, :source]

  @doc "Locks the route before membership and business rows, then checks the account's rights."
  def for_account(account_id, organization_id, action, callback)
      when is_integer(organization_id) and organization_id > 0 do
    with_account(account_id, organization_id, action, nil, callback)
  end

  def for_account(_, _, _, _), do: {:error, :organization_required}

  @doc "Checks a block under the organization lock before taking the membership lock."
  def for_account_in_block(
        account_id,
        organization_id,
        action,
        block,
        callback,
        lock \\ "FOR SHARE"
      )

  def for_account_in_block(account_id, organization_id, action, block, callback, lock)
      when is_integer(organization_id) and organization_id > 0 do
    with_account(account_id, organization_id, action, {:block, block, lock}, callback)
  end

  def for_account_in_block(_, _, _, _, _, _), do: {:error, :organization_required}

  def for_account_locked(account_id, organization_id, action, lock, callback)
      when is_integer(organization_id) and organization_id > 0 do
    with_account(account_id, organization_id, action, {:lock, lock}, callback)
  end

  def for_account_locked(_, _, _, _, _), do: {:error, :organization_required}

  defp with_account(account_id, organization_id, action, requirement, callback) do
    Repo.transact(fn ->
      with {:ok, route} <- lock_route(organization_id, :command),
           {:ok, context} <- active_context(route),
           :ok <- check_organization(organization_id, requirement),
           {:ok, member} <-
             Access.authorize(account_id, organization_id, action, prefix(context)) do
        Audit.with_source(:staff, account_id, fn -> callback.(context, member) end)
      else
        {:error, :not_found} -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  defp check_organization(_, nil), do: :ok

  defp check_organization(organization_id, {:lock, lock}) do
    case Ritmica.Blocks.lock_organization(organization_id, lock) do
      nil -> {:error, :not_found}
      _organization -> :ok
    end
  end

  defp check_organization(organization_id, {:block, block, lock}) do
    case Ritmica.Blocks.lock_organization(organization_id, lock) do
      %{enabled_blocks: blocks} when is_list(blocks) ->
        if block in blocks, do: :ok, else: {:error, :block_disabled}

      nil ->
        {:error, :not_found}
    end
  end

  @doc "Runs a command for an organization already verified by a trusted entry point."
  def for_organization(organization_id, callback)
      when is_integer(organization_id) and organization_id > 0 do
    Repo.transact(fn ->
      with {:ok, route} <- lock_route(organization_id, :command),
           {:ok, context} <- active_context(route) do
        callback.(context)
      end
    end)
  end

  def for_organization(_, _), do: {:error, :organization_required}

  @doc "Runs a trusted workflow using the current source for each local repository operation."
  def run(organization_id, callback) do
    for_organization(organization_id, &Repo.with_organization(&1, callback))
  end

  @doc "Acquires the route lock before all other locks in a switching transaction."
  def lock_route(organization_id, mode) when mode in [:command, :transition] do
    if not Repo.in_transaction?(), do: raise(ArgumentError, "route lock requires a transaction")

    query =
      from(r in "organization_routes",
        prefix: "platform",
        where: r.organization_id == ^organization_id,
        select: %{
          organization_id: r.organization_id,
          source: r.source,
          state: r.state,
          generation: r.generation,
          schema_version: r.schema_version
        }
      )

    locked =
      case mode do
        :command -> lock(query, "FOR SHARE")
        :transition -> lock(query, "FOR NO KEY UPDATE")
      end

    Access.found(Repo.one(locked))
  end

  @doc "Returns the explicitly selected Ecto query/insert prefix."
  def prefix(%__MODULE__{source: :legacy}), do: "public"

  def prefix(%__MODULE__{source: :studio, organization_id: organization_id}),
    do: studio_prefix(organization_id)

  def studio_prefix(organization_id)
      when is_integer(organization_id) and organization_id in 1..9_223_372_036_854_775_807,
      do: "org_#{organization_id}"

  def studio_prefix(_), do: raise(ArgumentError, "expected a positive organization ID")

  @doc "Scope a local query whose root has an organization_id column in both layouts."
  def scope(%__MODULE__{} = context, query) do
    query
    |> Ecto.Query.put_query_prefix(prefix(context))
    |> where([root], root.organization_id == ^context.organization_id)
  end

  @doc "Shared identity stays in its existing physical tables during compatibility."
  def studio?(organization_id) do
    Repo.exists?(
      from(r in "organization_routes",
        prefix: "platform",
        where: r.organization_id == ^organization_id and r.source == "studio"
      )
    )
  end

  @doc "Whether any organization still uses the shared business tables."
  def legacy_routes? do
    Repo.exists?(
      from(r in "organization_routes", prefix: "platform", where: r.source == "legacy")
    )
  end

  def shared_prefix, do: "public"

  defp active_context(%{state: "paused"}), do: {:error, :organization_paused}

  defp active_context(%{organization_id: organization_id, source: "legacy"}),
    do: {:ok, %__MODULE__{organization_id: organization_id, source: :legacy}}

  defp active_context(%{
         organization_id: organization_id,
         source: "studio",
         schema_version: version
       }) do
    if Ritmica.OrganizationMigrator.supported?(version),
      do: {:ok, %__MODULE__{organization_id: organization_id, source: :studio}},
      else: {:error, :unsupported_organization_schema}
  end
end

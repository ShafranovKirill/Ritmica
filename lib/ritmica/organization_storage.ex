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
    Repo.transact(fn ->
      with {:ok, route} <- lock_route(organization_id, :command),
           {:ok, member} <-
             Access.authorize(account_id, organization_id, action, route_prefix(route)),
           {:ok, context} <- active_context(route) do
        Audit.with_source(:staff, account_id, fn -> callback.(context, member) end)
      else
        {:error, :not_found} -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  def for_account(_, _, _, _), do: {:error, :organization_required}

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
        :transition -> lock(query, "FOR UPDATE")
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

  def shared_prefix, do: "public"

  defp route_prefix(%{source: "studio", organization_id: organization_id}),
    do: studio_prefix(organization_id)

  defp route_prefix(%{source: "legacy"}), do: shared_prefix()

  defp active_context(%{state: "paused"}), do: {:error, :organization_paused}

  defp active_context(%{organization_id: organization_id, source: "legacy"}),
    do: {:ok, %__MODULE__{organization_id: organization_id, source: :legacy}}

  defp active_context(%{
         organization_id: organization_id,
         source: "studio",
         schema_version: 1
       }),
       do: {:ok, %__MODULE__{organization_id: organization_id, source: :studio}}

  defp active_context(_), do: {:error, :unsupported_organization_schema}
end

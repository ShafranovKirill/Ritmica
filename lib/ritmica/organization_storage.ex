defmodule Ritmica.OrganizationStorage do
  @moduledoc """
  Resolves the organization route inside the transaction that uses it.

  Access locks the route before checking membership. Trusted jobs and public
  bindings resolve the organization before calling run/2. A context is local
  to the supplied callback.
  """

  import Ecto.Query

  alias Ritmica.Repo

  alias Ritmica.OrganizationStorage.Context
  @opaque t :: Context.t()

  @doc "Resolve the route inside the caller's transaction before taking any business locks."
  def lock_context(org) do
    with {:ok, route} <- read_route(org, :command), do: active_context(route)
  end

  @doc "Runs a command for an organization already verified by a trusted entry point."
  def for_organization(organization_id, callback)
      when is_integer(organization_id) and organization_id > 0 do
    Repo.transact(fn ->
      with {:ok, context} <- lock_context(organization_id) do
        callback.(context)
      end
    end)
  end

  def for_organization(_, _), do: {:error, :organization_required}

  @doc "Runs a trusted workflow using the current source for each local repository operation."
  def run(organization_id, callback) do
    for_organization(organization_id, &Repo.with_organization(&1, callback))
  end

  @doc "Acquires the route lock before all other locks during provisioning and schema upgrades."
  def lock_route(organization_id, mode) when mode in [:command, :transition] do
    with {:ok, route} <- read_route(organization_id, mode),
         do: {:ok, Map.delete(route, :primary_form_id)}
  end

  defp read_route(organization_id, mode) do
    if not Repo.in_transaction?(), do: raise(ArgumentError, "route lock requires a transaction")

    query =
      from(r in "organization_routes",
        prefix: "platform",
        where: r.organization_id == ^organization_id,
        select: %{
          organization_id: r.organization_id,
          source: r.source,
          schema_version: r.schema_version,
          primary_form_id: r.primary_form_id
        }
      )

    locked =
      case mode do
        :command -> lock(query, "FOR SHARE")
        :transition -> lock(query, "FOR NO KEY UPDATE")
      end

    case Repo.one(locked) do
      nil -> {:error, :not_found}
      route -> {:ok, route}
    end
  end

  defdelegate prefix(context), to: Context
  defdelegate studio_prefix(organization_id), to: Context

  @doc "Scope a local query whose root has an organization_id column in both layouts."
  def scope(%Context{} = context, query) do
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

  defp active_context(%{
         organization_id: organization_id,
         source: "legacy",
         schema_version: version
       }),
       do:
         {:ok,
          %Context{organization_id: organization_id, source: :legacy, schema_version: version}}

  defp active_context(%{
         organization_id: organization_id,
         source: "studio",
         primary_form_id: form_id,
         schema_version: version
       }) do
    if Ritmica.StudioHistory.supported?(version),
      do:
        {:ok,
         %Context{
           organization_id: organization_id,
           source: :studio,
           schema_version: version,
           primary_form_id: form_id
         }},
      else: {:error, :unsupported_organization_schema}
  end
end

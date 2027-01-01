defmodule Ritmica.Access.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{account: :bigint, company: :bigint, location: :bigint},
      scopes: [:company],
      policies: [:access],
      lifecycles: [:current],
      projections: %{reference: %{}},
      filters: %{},
      limits: %{
        owner: %{
          page_default: 30,
          page_max: 100,
          sources_max: 1,
          group_default: 20,
          group_max: 20,
          items_max: 2000,
          string_bytes: 4096,
          token_bytes: 8192
        }
      },
      questions: [
        question(:account_company, :account, :company, :exists),
        question(:account_location, :account, :location, :exists),
        question(:allowed_locations, :account, :location, :grouped)
      ]
    }
    |> Ritmica.RelationRead.preloaded()
  end

  @impl true
  defdelegate authorize_projection(grant, request), to: Ritmica.RelationRead

  defp question(key, from, to, action) do
    profile = %{
      consumer: key,
      limits: :owner,
      archive: :current,
      denial_test: "test/foundation/people_relations_test.exs",
      budget: 1
    }

    %{
      key: key,
      version: if(action == :grouped, do: 1, else: 2),
      from: from,
      to: to,
      scope: :company,
      policy: :access,
      lifecycle: :current,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection: if(action == :page, do: :reference),
      ordering: [{:target_id, :asc, :last}],
      traversal: :live,
      definition: "lib/ritmica/access/relations.ex",
      operations: %{action => profile}
    }
  end

  @impl true
  def read(_, _), do: {:error, :forbidden}

  @impl true
  def load_set(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)
  def load_set(_, _), do: {:error, :forbidden}
end

defmodule Ritmica.Access.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [access: Ritmica.Access.Relations],
    cursor: Ritmica.RelationCursor
end

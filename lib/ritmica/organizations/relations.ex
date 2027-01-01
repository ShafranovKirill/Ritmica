defmodule Ritmica.Organizations.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{account: :bigint, company: :bigint, location: :bigint},
      scopes: [:company],
      policies: [:organizations],
      lifecycles: [:current],
      projections: %{reference: %{position: :integer}},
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
        question(:operator_companies, :account, :company, :page),
        question(:operator_company, :account, :company, :exists),
        question(:operator_locations, :company, :location, :page)
      ]
    }
    |> Ritmica.RelationRead.preloaded()
  end

  @impl true
  defdelegate authorize_projection(grant, request), to: Ritmica.RelationRead

  @impl true
  defdelegate projection_before?(key, left, right), to: Ritmica.RelationRead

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
      policy: :organizations,
      lifecycle: :current,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection: if(action == :page, do: :reference),
      ordering:
        if(action == :page,
          do: [{:position, :asc, :last}, {:target_id, :asc, :last}],
          else: [{:target_id, :asc, :last}]
        ),
      traversal: :live,
      definition: "lib/ritmica/organizations/relations.ex",
      operations: %{action => profile}
    }
  end

  @impl true
  def read(_, _), do: {:error, :forbidden}
end

defmodule Ritmica.Organizations.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [organizations: Ritmica.Organizations.Relations],
    cursor: Ritmica.RelationCursor
end

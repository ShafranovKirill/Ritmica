defmodule Ritmica.Operations.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{
        attempt: :bigint,
        company: :bigint
      },
      scopes: [:company],
      policies: [:operations],
      lifecycles: [:current, :history],
      projections: %{reference: %{position: :integer}},
      filters: %{},
      limits: %{
        owner: %{
          page_default: 30,
          page_max: 100,
          sources_max: 100,
          group_default: 20,
          group_max: 20,
          items_max: 2000,
          string_bytes: 4096,
          token_bytes: 8192
        }
      },
      questions: [
        question(:unsettled_payment, :company, :attempt, :current)
      ]
    }
    |> Ritmica.RelationRead.preloaded()
  end

  @impl true
  defdelegate authorize_projection(grant, request), to: Ritmica.RelationRead

  @impl true
  defdelegate projection_before?(key, left, right), to: Ritmica.RelationRead

  defp question(key, from, to, lifecycle) do
    profile = %{
      consumer: key,
      limits: :owner,
      archive: lifecycle,
      denial_test: "test/growth/service_relations_test.exs",
      budget: 1
    }

    %{
      key: key,
      version: 2,
      from: from,
      to: to,
      scope: :company,
      policy: :operations,
      lifecycle: lifecycle,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection: :reference,
      ordering: [{:position, :asc, :last}, {:target_id, :asc, :last}],
      traversal: :live,
      definition: "lib/ritmica/operations/relations.ex",
      operations: %{page: profile}
    }
  end

  def rows(rows, name, source, type, id \\ & &1.id) do
    :ok =
      Ritmica.RelationRead.projected_rows(
        Ritmica.Operations.RelationDirectory,
        {:operations, name},
        source,
        type,
        rows,
        id
      )

    rows
  end

  @impl true
  def read(_, _), do: {:error, :forbidden}
end

defmodule Ritmica.Operations.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [operations: Ritmica.Operations.Relations],
    cursor: Ritmica.RelationCursor
end

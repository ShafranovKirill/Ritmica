defmodule Ritmica.Public.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{
        account: :bigint,
        booking: :bigint,
        calendar_link: :bigint,
        customer: :bigint,
        performer: :bigint,
        service: :bigint
      },
      scopes: [:company],
      policies: [:public],
      lifecycles: [:current],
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
        question(:calendar_owner, :calendar_link, :account, :page),
        question(:published_staff, :service, :performer, :page),
        question(:preview_staff, :service, :performer, :page),
        question(:client_visits, :customer, :booking, :page)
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
      denial_test: "test/scheduling/visit_relations_test.exs",
      budget: 1
    }

    %{
      key: key,
      version: if(action == :grouped, do: 1, else: 2),
      from: from,
      to: to,
      scope: :company,
      policy: :public,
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
      definition: "lib/ritmica/public/relations.ex",
      operations: %{action => profile}
    }
  end

  def rows(rows, name, source, type, id \\ & &1.id) do
    :ok =
      Ritmica.RelationRead.projected_rows(
        Ritmica.Public.RelationDirectory,
        {:public, name},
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

defmodule Ritmica.Public.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [public: Ritmica.Public.Relations],
    cursor: Ritmica.RelationCursor
end

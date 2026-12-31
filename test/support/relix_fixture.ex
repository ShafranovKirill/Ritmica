defmodule Ritmica.RelixFixture do
  def catalog(key, actions) do
    profile = %{
      consumer: :fixture,
      limits: :small,
      archive: :active,
      denial_test: "test/foundation/relix_test.exs",
      budget: 0
    }

    q = %{
      key: key,
      version: 1,
      from: :team,
      to: :person,
      cardinality: :many_to_many,
      scope: :company,
      policy: :view,
      lifecycle: :active,
      identity: :target,
      sources: [:direct],
      ordering: [{:target_id, :asc, :last}],
      operations: Map.new(actions, &{&1, profile}),
      definition: "test/support/relix_fixture.ex"
    }

    %{
      types: %{team: :bigint, person: :bigint, external: :uuid},
      scopes: [:company],
      policies: [:view],
      lifecycles: [:active],
      projections: %{card: %{name: :string}},
      filters: %{active: %{type: :boolean, default: true}},
      limits: %{
        small: %{
          string_bytes: 32,
          token_bytes: 4096,
          page_default: 1,
          page_max: 2,
          sources_max: 4,
          group_default: 1,
          group_max: 2,
          items_max: 8
        }
      },
      questions: [q]
    }
  end

  defmodule People do
    @behaviour Relix.Relations.Provider
    @impl true
    def definitions do
      catalog = Ritmica.RelixFixture.catalog(:members, [:page, :batch, :count, :exists])
      [q] = catalog.questions

      members =
        Map.merge(q, %{
          sources: [:rule, :snapshot],
          traversal: :versioned,
          projection: :card,
          ordering: [{:name, :asc, :last}, {:target_id, :asc, :last}],
          filters: [:active]
        })

      %{catalog | questions: [members]}
    end

    @impl true
    def read(%{allowed: true, origin: origin}, %{operation: op, filters: filters}) do
      rows = fn
        {:team, 1} when filters.active -> [{"Kim", 2}, {"Kim", 3}]
        _ -> []
      end

      case op do
        {:count, ref} ->
          {:ok, %{value: length(rows.(ref)), origin: origin}}

        {:exists, ref, {:person, id}} ->
          {:ok, %{value: List.keymember?(rows.(ref), id, 1), origin: origin}}

        {:page, ref, n, pos} ->
          {:ok, page(rows.(ref), n, pos, origin)}

        {:batch, refs, n} ->
          {:ok, Map.new(refs, &{&1, page(rows.(&1), n, nil, origin)})}
      end
    end

    def read(_, _), do: {:error, :forbidden}

    defp page(rows, limit, pos, origin) do
      visible =
        Enum.drop_while(rows, fn {name, id} -> pos != nil and [name, id] <= pos.values end)

      {head, tail} = visible |> Enum.take(limit + 1) |> Enum.split(limit)
      items = for {name, id} <- head, do: %{target: {:person, id}, fields: %{name: name}}
      next = if tail != [], do: Tuple.to_list(List.last(head))
      %{items: items, origin: origin, next: next}
    end
  end

  defmodule Links do
    @behaviour Relix.Relations.Provider
    @impl true
    def definitions, do: Ritmica.RelixFixture.catalog(:links, [:grouped, :union])

    @impl true
    def read(_, _), do: {:error, :forbidden}

    @impl true
    def load_set(%{allowed: true, edges: edges}, %{operation: {action, refs}}) do
      groups = Map.new(refs, fn ref -> {ref, for({^ref, target} <- edges, do: target)} end)

      case action do
        :grouped -> {:ok, groups}
        :union -> {:ok, groups |> Map.values() |> List.flatten() |> Enum.uniq() |> Enum.sort()}
      end
    end

    def load_set(_, _), do: {:error, :forbidden}
  end
end

defmodule Ritmica.RelixFixture.Directory do
  use Relix.Relations.Registry,
    providers: [sample: Ritmica.RelixFixture.People],
    cursor: Ritmica.RelationCursor
end

defmodule Ritmica.RelixFixture.Index do
  use Relix.Relations.Registry, providers: [links: Ritmica.RelixFixture.Links]
end

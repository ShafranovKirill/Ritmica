defmodule Ritmica.Catalog.AssignmentKey do
  @moduledoc false
  @behaviour Relix.Relations.Codec
  @impl true
  def normalize({id, location} = pair)
      when id in 1..9_223_372_036_854_775_807 and location in 1..9_223_372_036_854_775_807,
      do: {:ok, pair}

  def normalize(_), do: :error
end

defmodule Ritmica.Catalog.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider
  alias Ritmica.Catalog.{AssignmentKey, AssignmentRead, ServiceRead}

  @ordered ~w(location_offerings service_placements local_placements service_performers local_service_performers)a

  @impl true
  def definitions do
    limits = %{
      page_default: 30,
      page_max: 100,
      sources_max: 100,
      group_default: 20,
      group_max: 20,
      items_max: 2000,
      string_bytes: 4096,
      token_bytes: 8192
    }

    %{
      types: %{
        benefit_type: :bigint,
        company: :bigint,
        category: :bigint,
        service: :bigint,
        performer: :bigint,
        location: :bigint,
        offering: :bigint,
        service_assignment: AssignmentKey,
        performer_assignment: AssignmentKey
      },
      scopes: [:network, :location],
      policies: [:journal, :network_catalog, :manage, :catalog, :branch_settings],
      lifecycles: [:active, :staff, :complete],
      projections: %{
        service: %{name: :string, branch_visible: :boolean},
        performer: %{name: :string},
        placement: %{
          staff_readable: :boolean,
          location_visible: :boolean,
          service_visible: :boolean,
          category_visible: :boolean
        },
        offering: %{
          performer_id: :integer,
          service_id: :integer,
          price_minor: :integer,
          currency: :string
        }
      },
      filters: %{include_dismissed: %{type: :boolean, default: false}},
      limits: %{
        screen: limits,
        windows: %{limits | sources_max: 104},
        network: %{limits | sources_max: 1, items_max: 1_000_000}
      },
      questions: [
        question(:window_location, :performer, :location, :location, :journal, nil),
        question(
          :selectable_pass_types,
          :service,
          :benefit_type,
          :network,
          :network_catalog,
          nil
        ),
        question(:local_pass_dependency, :service, :company, :network, :network_catalog, nil),
        question(:service_pass_types, :service, :benefit_type, :network, :network_catalog, nil),
        question(:service_locations, :service, :location, :network, :network_catalog, nil),
        question(:performer_locations, :performer, :location, :network, :manage, nil),
        question(:category_locations, :category, :location, :network, :network_catalog, nil),
        question(:category_services, :category, :service, :network, :network_catalog, nil),
        question(
          :category_assignments,
          :category,
          :service_assignment,
          :network,
          :network_catalog,
          nil
        ),
        question(
          :service_assignments,
          :company,
          :service_assignment,
          :network,
          :network_catalog,
          nil
        ),
        question(:performer_assignments, :company, :performer_assignment, :network, :manage, nil),
        question(:location_services, :location, :service, :location, :branch_settings, :service),
        question(:location_performers, :location, :performer, :location, :catalog, :performer),
        question(
          :service_placements,
          :service,
          :location,
          :network,
          :network_catalog,
          :placement
        ),
        question(:local_placements, :service, :location, :location, :catalog, :placement),
        question(
          :service_performers,
          :service,
          :performer,
          :network,
          :network_catalog,
          :performer
        ),
        question(
          :local_service_performers,
          :service,
          :performer,
          :location,
          :catalog,
          :performer
        ),
        question(:location_offerings, :location, :offering, :location, :catalog, :offering)
      ]
    }
    |> Ritmica.RelationRead.preloaded(@ordered)
  end

  @impl true
  defdelegate authorize_projection(grant, request), to: Ritmica.RelationRead

  defp question(key, from, to, scope, policy, projection) do
    lifecycle =
      case key do
        :location_performers -> :staff
        :local_pass_dependency -> :complete
        _ -> :active
      end

    action =
      cond do
        key == :local_pass_dependency -> :exists
        key == :category_services -> :count
        projection -> :page
        true -> :grouped
      end

    profile = %{
      consumer: key,
      limits: if(projection || key == :service_pass_types, do: :screen, else: :network),
      archive: lifecycle,
      denial_test: "test/catalog/relations_test.exs",
      budget: 1
    }

    operations =
      case key do
        :window_location ->
          %{
            search_set:
              Map.merge(profile, %{
                limits: :windows,
                modes: [:all],
                targets_max: 1,
                consumer: :journal_windows,
                input_bytes: 8192,
                output_bytes: 128,
                timeout_ms: 15_000,
                denial_test: "test/scheduling/journal_windows_test.exs"
              })
          }

        key when key in [:service_locations, :performer_locations] ->
          %{grouped: profile, exists: profile}

        _ ->
          %{action => profile}
      end

    name = if projection in [:service, :performer], do: [{:name, :asc, :last}], else: []

    %{
      key: key,
      version:
        if(
          key in @ordered or Map.has_key?(operations, :count) or Map.has_key?(operations, :exists),
          do: 2,
          else: 1
        ),
      from: from,
      to: to,
      scope: scope,
      policy: policy,
      lifecycle: lifecycle,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection: projection,
      ordering: name ++ [{:target_id, :asc, :last}],
      traversal: :live,
      filters: if(key == :location_performers, do: [:include_dismissed], else: []),
      definition: "lib/ritmica/catalog/relations.ex",
      operations: operations
    }
  end

  @impl true
  def search(grant, %{
        key: {:catalog, :window_location},
        mode: :all,
        action: :search_set,
        sources: [_ | _] = sources,
        targets: [location: branch] = targets,
        timeout_ms: timeout,
        budget: 1
      })
      when is_reference(grant) do
    case Process.delete({__MODULE__, grant}) do
      {org, ^sources, ^targets} ->
        ids = Enum.map(sources, &elem(&1, 1))

        if AssignmentRead.all_assigned?(org, ids, branch, timeout),
          do: {:ok, targets},
          else: {:ok, []}

      _ ->
        {:error, :forbidden}
    end
  end

  def search(_, _), do: {:error, :forbidden}

  @impl true
  def load_set(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)

  def load_set(%{cursor_scope: %{actor: actor, company: org, channel: :panel}}, %{
        key: {:catalog, key},
        operation: {:grouped, [{:company, org} = source]},
        items_max: max
      })
      when key in [:service_assignments, :performer_assignments] and is_integer(actor) do
    {kind, type} =
      if key == :service_assignments,
        do: {:service, :service_assignment},
        else: {:performer, :performer_assignment}

    with {:ok, groups} <- AssignmentRead.list(actor, org, kind) do
      pairs = for {id, locations} <- groups, location <- locations, do: {type, {id, location}}

      if length(pairs) <= max,
        do: {:ok, %{source => Enum.sort(pairs)}},
        else: {:error, :unavailable}
    end
  end

  def load_set(_, _), do: {:error, :forbidden}

  @impl true
  def read(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)

  def read(%{cursor_scope: %{actor: actor, company: org, channel: :panel} = scope}, %{
        key: {:catalog, key},
        operation: {:page, source, n, pos},
        filters: filters
      })
      when is_integer(actor) do
    with {:ok, rows} <- page_rows(key, actor, org, source, filters, scope, n, pos) do
      {head, tail} = Enum.split(rows, n)
      next = if tail != [], do: elem(List.last(head), 0)
      {:ok, %{origin: %{kind: :direct}, items: Enum.map(head, &elem(&1, 1)), next: next}}
    end
  end

  def read(_, _), do: {:error, :forbidden}

  defp page_rows(key, a, o, {:location, b}, filters, _, n, pos)
       when key in [:location_services, :location_performers, :location_offerings] do
    with {:ok, rows} <- ServiceRead.relation_rows(a, o, b, key, filters, n, pos) do
      {type, keys} =
        case key do
          :location_services ->
            {:service, [:name, :branch_visible]}

          :location_performers ->
            {:performer, [:name]}

          :location_offerings ->
            {:offering, [:performer_id, :service_id, :price_minor, :currency]}
        end

      {:ok, Enum.map(rows, &item(type, &1, keys))}
    end
  end

  defp page_rows(key, a, o, source, filters, scope, n, pos) do
    with {:ok, rows} <- rows(key, a, o, source, filters, scope) do
      visible =
        rows
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.drop_while(fn {values, _} -> pos != nil and values <= pos.values end)

      {:ok, Enum.take(visible, n + 1)}
    end
  end

  defp rows(key, a, o, {:service, id}, _, scope)
       when key in [
              :service_placements,
              :local_placements,
              :service_performers,
              :local_service_performers
            ] do
    local = key in [:local_placements, :local_service_performers]
    location = if local, do: Map.get(scope, :location), else: :network

    with true <- not local or is_integer(location),
         {:ok, places} <- ServiceRead.placements(a, o, id, location) do
      cond do
        map_size(places) == 0 ->
          {:error, :not_found}

        key in [:service_performers, :local_service_performers] ->
          people = placement_people(places)

          if Enum.any?(places, fn {_, v} -> v.staff_readable end),
            do: {:ok, Enum.map(people, &item(:performer, &1, [:name]))},
            else: {:error, :not_found}

        true ->
          {:ok,
           for(
             {b, v} <- places,
             do:
               item(:location, Map.put(v, :id, b), [
                 :staff_readable,
                 :location_visible,
                 :service_visible,
                 :category_visible
               ])
           )}
      end
    else
      false -> {:error, :not_found}
      error -> error
    end
  end

  defp rows(_, _, _, _, _, _), do: {:error, :forbidden}

  def placement_people(places) do
    places
    |> Enum.flat_map(fn {_, place} -> if place.staff_readable, do: place.people, else: [] end)
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(&{&1.name, &1.id})
  end

  defp item(type, row, keys) do
    values = if :name in keys, do: [row.name, row.id], else: [row.id]
    {values, %{target: {type, row.id}, fields: Map.take(row, keys)}}
  end
end

defmodule Ritmica.Catalog.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [catalog: Ritmica.Catalog.Relations],
    cursor: Ritmica.RelationCursor
end

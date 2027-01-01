defmodule Ritmica.Spaces.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Spaces.Directory

  @impl true
  def definitions do
    %{
      types: %{service: :bigint, space: :bigint, location: :bigint},
      scopes: [:network, :location],
      policies: [:network_catalog, :edit_branch],
      lifecycles: [:active],
      projections: %{space: %{name: :string, all_services: :boolean}, ref: %{}},
      filters: %{},
      limits: %{
        screen: %{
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
        question(:network_spaces, :location, :space, :network_catalog),
        question(:location_spaces, :location, :space, :edit_branch),
        question(:network_explicit_services, :space, :service, :network_catalog),
        question(:explicit_services, :space, :service, :edit_branch),
        question(:compatible_spaces, :service, :space, :edit_branch)
      ]
    }
    |> Ritmica.RelationRead.preloaded([:explicit_services, :network_explicit_services])
  end

  @impl true
  defdelegate authorize_projection(grant, request), to: Ritmica.RelationRead

  defp question(key, from, to, policy) do
    profile = %{
      consumer: :service_editor,
      limits: :screen,
      archive: :active,
      denial_test: "test/catalog/relations_test.exs",
      budget: 1
    }

    %{
      key: key,
      version: if(to == :service, do: 2, else: 1),
      from: from,
      to: to,
      scope: if(policy == :network_catalog, do: :network, else: :location),
      policy: policy,
      lifecycle: :active,
      cardinality: :many_to_many,
      identity: :target,
      sources: if(key == :compatible_spaces, do: [:direct, :rule], else: [:direct]),
      projection: if(to == :space, do: :space, else: :ref),
      ordering:
        if(to == :space, do: [{:position, :asc, :last}], else: []) ++ [{:target_id, :asc, :last}],
      traversal: :live,
      definition: "lib/ritmica/spaces/relations.ex",
      operations: %{page: profile, batch: profile}
    }
  end

  @impl true
  def read(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)

  def read(%{cursor_scope: %{actor: a, company: o, channel: :panel} = scope}, %{
        key: {:spaces, key},
        operation: op
      })
      when is_integer(a) and
             ((tuple_size(op) == 4 and elem(op, 0) == :page) or
                (tuple_size(op) == 3 and elem(op, 0) == :batch)) and
             key in [
               :network_spaces,
               :network_explicit_services,
               :location_spaces,
               :explicit_services,
               :compatible_spaces
             ] do
    permission =
      if key in [:network_spaces, :network_explicit_services],
        do: :network_catalog,
        else: :edit_branch

    Access.run(a, o, permission, fn member ->
      {refs, n, pos} =
        case op do
          {:page, ref, n, pos} -> {[ref], n, pos}
          {:batch, refs, n} -> {refs, n, nil}
        end

      branches =
        if key in [:network_spaces, :location_spaces],
          do: Enum.map(refs, &elem(&1, 1)),
          else: [scope[:location]]

      if Enum.all?(branches, &is_integer/1) and
           Repo.all(from(b in Access.branches(member), where: b.id in ^branches, select: b.id))
           |> Enum.sort() == Enum.sort(branches) do
        rooms =
          Repo.all(
            from(s in Directory.query(o, branches),
              where: is_nil(s.archived_at),
              order_by: [s.position, s.id],
              select: map(s, [:id, :branch_id, :position, :service_mode, :name])
            )
          )

        {links, available} =
          if key in [:network_spaces, :location_spaces] do
            {%{}, %{}}
          else
            {Directory.links(o, branches), Directory.available_services(o, branches)}
          end

        with {:ok, groups} <- groups(key, rooms, links, available, branches, refs) do
          pages = Map.new(refs, fn ref -> {ref, page(Map.get(groups, ref, []), key, n, pos)} end)
          if elem(op, 0) == :page, do: {:ok, Map.fetch!(pages, hd(refs))}, else: {:ok, pages}
        end
      else
        {:error, :not_found}
      end
    end)
  end

  def read(_, _), do: {:error, :forbidden}

  defp groups(key, rooms, links, available, [branch], refs)
       when key in [:explicit_services, :network_explicit_services] do
    visible = MapSet.new(Map.get(available, branch, []))

    groups =
      Map.new(rooms, fn room ->
        ids = if room.service_mode == :all, do: [], else: Enum.uniq(Map.get(links, room.id, []))

        rows =
          for id <- ids,
              MapSet.member?(visible, id),
              do: {[id], %{target: {:service, id}, fields: %{}}}

        {{:space, room.id}, rows}
      end)

    if Enum.all?(refs, &Map.has_key?(groups, &1)), do: {:ok, groups}, else: {:error, :not_found}
  end

  defp groups(:compatible_spaces, rooms, links, available, [branch], refs) do
    visible = MapSet.new(Map.get(available, branch, []))

    if Enum.all?(refs, fn {:service, id} -> MapSet.member?(visible, id) end) do
      explicit = Map.new(links, fn {room, ids} -> {room, MapSet.new(ids)} end)

      {:ok,
       Map.new(refs, fn {:service, id} = ref ->
         rows =
           Stream.flat_map(rooms, fn room ->
             cond do
               room.service_mode == :all ->
                 [room_item(room, :rule)]

               MapSet.member?(Map.get(explicit, room.id, MapSet.new()), id) ->
                 [room_item(room, :direct)]

               true ->
                 []
             end
           end)

         {ref, rows}
       end)}
    else
      {:error, :not_found}
    end
  end

  defp groups(key, rooms, _, _, _, _) when key in [:location_spaces, :network_spaces] do
    {:ok, Enum.group_by(rooms, &{:location, &1.branch_id}, &room_item(&1, nil))}
  end

  # Validate the pre-change composition under the command's branch locks.
  # Keep the original write order and use only the rows already in memory.
  @doc false
  def check_compatibility(service, spaces, links, available) do
    query = %{key: {:spaces, :compatible_spaces}, scope: :location}
    source = {:service, service}
    rooms = Enum.group_by(spaces, & &1.branch_id)

    Enum.reduce_while(available, :ok, fn {branch, ids}, _ ->
      if service in ids do
        ordered = Map.get(rooms, branch, []) |> Enum.sort_by(&{&1.position, &1.id})
        local = Map.take(links, Enum.map(ordered, & &1.id))

        with {:ok, rows} <-
               groups(:compatible_spaces, ordered, local, available, [branch], [source]),
             items = Enum.map(Map.fetch!(rows, source), &elem(&1, 1)),
             :ok <-
               Ritmica.RelationRead.pages(
                 Ritmica.Spaces.RelationDirectory,
                 query,
                 source,
                 items,
                 %{kind: :mixed}
               ) do
          {:cont, :ok}
        else
          error -> {:halt, error}
        end
      else
        {:cont, :ok}
      end
    end)
  end

  defp room_item(room, reason) do
    item = %{
      target: {:space, room.id},
      fields: %{name: room.name, all_services: room.service_mode == :all}
    }

    {[room.position, room.id],
     if(reason, do: Map.put(item, :origin, %{kind: reason}), else: item)}
  end

  defp page(rows, key, n, pos) do
    {head, tail} =
      rows
      |> Stream.drop_while(fn {values, _} -> pos != nil and values <= pos.values end)
      |> Enum.take(n + 1)
      |> Enum.split(n)

    %{
      items: Enum.map(head, &elem(&1, 1)),
      origin: %{kind: if(key == :compatible_spaces, do: :mixed, else: :direct)},
      next: if(tail != [], do: elem(List.last(head), 0))
    }
  end
end

defmodule Ritmica.Spaces.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [spaces: Ritmica.Spaces.Relations],
    cursor: Ritmica.RelationCursor
end

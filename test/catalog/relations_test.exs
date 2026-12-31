defmodule Ritmica.Catalog.RelationsTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Catalog, Organizations, Spaces}
  alias Ritmica.Catalog.RelationDirectory, as: CatalogRead
  alias Ritmica.Spaces.RelationDirectory, as: Rooms
  alias Relix.Relations.Sets

  setup do
    s = provisioned_studio("relations-stage-three")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    other = add_branch(s)
    id = s.service.id
    {:ok, _} = Catalog.replace_assignments(a, o, :service, id, [b, other.id], :any, nil)
    person = performer(s)
    offer(s, person, other, %{price_minor: 99000, public: true})

    ctx = %{
      cursor_scope: %{actor: a, company: o, channel: :panel, permissions: :owner, location: b}
    }

    %{s: s, a: a, o: o, b: b, second: other.id, id: id, p: person.id, ctx: ctx}
  end

  defp q(key, scope \\ :location), do: %{key: {:catalog, key}, scope: scope}
  defp rooms(key, scope \\ :location), do: %{key: {:spaces, key}, scope: scope}

  test "network pairs and reverse cards use independent grants", %{
    a: a,
    o: o,
    b: b,
    second: second,
    id: id,
    p: p,
    ctx: ctx
  } do
    for {key, type, source, legacy} <- [
          {:service_assignments, :service_assignment, id, Catalog.assignments(a, o, :service)},
          {:performer_assignments, :performer_assignment, p, Catalog.performer_assignments(a, o)}
        ] do
      {:ok, map} = legacy
      assert Enum.sort(map[source]) == Enum.sort([b, second])

      assert {:ok, groups} =
               Sets.load(CatalogRead, ctx, {:catalog, key}, :grouped, [{:company, o}])

      assert groups[{:company, o}] == Enum.sort([{type, {source, b}}, {type, {source, second}}])

      assert {:error, :forbidden} =
               Sets.load(CatalogRead, ctx, {:catalog, key}, :grouped, [{:company, o + 1}])

      assert {:error, :unsupported_operation} =
               CatalogRead.page(ctx, q(key, :network), {:company, o})
    end

    for branch <- [b, second] do
      {:ok, [service]} = Catalog.branch_service_definitions(a, o, branch)
      {:ok, [person]} = Catalog.branch_performers(a, o, branch)

      assert {:ok, %{items: [%{target: {:service, ^id}, fields: fields}]}} =
               CatalogRead.page(ctx, q(:location_services), {:location, branch})

      assert fields == Map.take(service, [:name, :branch_visible])

      for flag <- [false, true] do
        assert {:ok, %{items: [%{target: {:performer, ^p}, fields: fields}]}} =
                 CatalogRead.page(
                   ctx,
                   Map.put(q(:location_performers), :filters, %{include_dismissed: flag}),
                   {:location, branch}
                 )

        assert fields == %{name: person.name}
      end
    end

    denied = put_in(ctx.cursor_scope.actor, account().id)

    for key <- [:location_services, :location_performers, :location_offerings] do
      assert {:error, _} = CatalogRead.page(denied, q(key), {:location, b})

      assert {:error, :not_found} =
               CatalogRead.page(ctx, q(key), {:location, 9_223_372_036_854_775_807})

      assert {:error, :invalid_input} = CatalogRead.page(ctx, q(key), {:location, b}, limit: 101)
    end

    assert {:error, :forbidden} = Catalog.Relations.read(%{}, %{})
  end

  test "one person, two placements and two separate prices", %{
    a: a,
    o: o,
    b: b,
    second: second,
    id: id,
    p: p,
    ctx: ctx
  } do
    assert {:ok, %{items: [%{target: {:performer, ^p}}]}} =
             CatalogRead.page(ctx, q(:service_performers, :network), {:service, id})

    for {key, scope, place} <- [
          {:service_placements, :network, :network},
          {:local_placements, :location, b}
        ] do
      {:ok, legacy} = Catalog.service_placements(a, o, id, place)
      {:ok, page} = CatalogRead.page(ctx, q(key, scope), {:service, id})

      assert Map.new(page.items, fn %{target: {:location, l}, fields: f} -> {l, f} end) ==
               Map.new(legacy, fn {l, v} -> {l, Map.delete(v, :people)} end)
    end

    offers =
      for branch <- [b, second] do
        {:ok, [offer]} = Catalog.list_offerings(a, o, branch)

        {:ok, %{items: [item]}} =
          CatalogRead.page(ctx, q(:location_offerings), {:location, branch})

        assert item.target == {:offering, offer.id}

        assert item.fields ==
                 Map.take(offer, [:performer_id, :service_id, :price_minor, :currency])

        item
      end

    assert length(Enum.uniq_by(offers, & &1.target)) == 2
    assert Enum.map(offers, & &1.fields.price_minor) == [150_000, 99000]
  end

  test "editor batches, explicit services and future services", %{
    a: a,
    o: o,
    b: b,
    second: second,
    id: id,
    ctx: ctx
  } do
    {:ok, [room]} = Spaces.list_spaces(a, o, second)

    {:ok, _} =
      Organizations.update_branch(a, o, second, %{
        "spaces" => [%{"id" => room.id, "service_mode" => "selected", "service_ids" => [id]}]
      })

    {:ok, future} = Catalog.create_service(a, o, %{name: "Новая", duration_minutes: 30})
    {:ok, _} = Catalog.replace_assignments(a, o, :service, future.id, [b, second], :any, nil)
    network = rooms(:network_spaces, :network)
    refs = [{:location, b}, {:location, second}]
    {:ok, pages} = Rooms.batch(ctx, network, refs ++ refs)
    {:ok, old} = Catalog.service_space_options(a, o, :network)

    for {:location, l} = ref <- refs do
      {:ok, local} = Catalog.service_space_options(a, o, l)
      assert old.options[l] == local.options[l]
      assert {:ok, page} = Rooms.page(ctx, rooms(:location_spaces), ref)
      assert pages[ref] == page

      assert page.items ==
               Enum.map(local.options[l], fn r ->
                 %{target: {:space, r.id}, fields: Map.take(r, [:name, :all_services])}
               end)

      location = put_in(ctx.cursor_scope.location, l)

      {:ok, groups} =
        Rooms.batch(location, rooms(:compatible_spaces), [{:service, id}, {:service, future.id}])

      assert %{origin: %{kind: :mixed}, items: [%{origin: %{kind: reason}}]} =
               groups[{:service, id}]

      assert reason == if(l == b, do: :rule, else: :direct)
      assert length(groups[{:service, future.id}].items) == if(l == b, do: 1, else: 0)
      [r] = local.options[l]
      {:ok, explicit} = Rooms.page(location, rooms(:explicit_services), {:space, r.id})
      assert Enum.map(explicit.items, & &1.target) == Enum.map(r.service_ids, &{:service, &1})
    end

    assert {:error, :not_found} =
             Rooms.batch(ctx, network, [{:location, 9_223_372_036_854_775_807} | refs])

    assert {:error, :invalid_input} = Rooms.batch(ctx, network, List.duplicate(hd(refs), 101))
    assert {:error, :unsupported_operation} = Rooms.count(ctx, network, hd(refs))
    assert {:error, :forbidden} = Spaces.Relations.read(%{}, %{})
  end
end

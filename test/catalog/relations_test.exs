defmodule Ritmica.Catalog.RelationsTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Catalog, Organizations, Spaces}
  alias Ritmica.Catalog.RelationDirectory, as: CatalogRead
  alias Ritmica.Spaces.RelationDirectory, as: Rooms
  alias Relix.Relations.Sets
  import Relix.Relations.ContractTest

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

      {{:ok, groups}, _, sql} =
        Ritmica.QueryProbe.capture(
          fn ->
            Sets.load(CatalogRead, ctx, {:catalog, key}, :grouped, [{:company, o}])
          end,
          self()
        )

      assert length(sql) <= 8

      assert Enum.count(
               sql,
               &String.contains?(&1.sql, ["service_branches", "performer_branches"])
             ) == 1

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

    assert {:ok, %{items: [%{target: {:performer, ^p}}]}} =
             CatalogRead.page(ctx, q(:local_service_performers), {:service, id})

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

  test "batch matches independent room facts and denies unrelated callers", %{
    a: actor,
    o: org,
    b: b,
    second: second,
    ctx: ctx
  } do
    query = rooms(:network_spaces, :network)
    {:ok, question} = Relix.Relations.lookup(Rooms, query.key)
    refs = [location: b, location: second]
    [left, right] = refs

    facts =
      Map.new(refs, fn {:location, id} = ref ->
        {:ok, [room]} = Spaces.list_spaces(actor, org, id)
        item = %{target: {:space, room.id}, fields: %{name: room.name, all_services: true}}
        {ref, %{items: [item], origin: %{kind: :direct}, next: nil}}
      end)

    foreign = account().id

    options = [
      oracle: fn
        ^actor -> {:ok, facts}
        ^foreign -> {:error, :forbidden}
      end,
      run: fn user -> Rooms.batch(put_in(ctx.cursor_scope.actor, user), query, refs ++ refs) end
    ]

    assert_complete(question, [actor, foreign], options)

    changes = [
      missing_group: fn {:ok, groups} -> {:ok, Map.delete(groups, right)} end,
      lost_link: fn {:ok, groups} -> {:ok, put_in(groups, [left, :items], [])} end,
      extra_link: fn {:ok, groups} ->
        {:ok, update_in(groups, [left, :items], &(&1 ++ groups[right].items))}
      end,
      substituted: fn {:ok, groups} ->
        {:ok, put_in(groups, [left, :items], groups[right].items)}
      end,
      regrouped: fn {:ok, groups} -> {:ok, %{left => groups[right], right => groups[left]}} end
    ]

    assert_rejects_mutations(
      question,
      [{actor, changes}, {foreign, [leak: fn _ -> {:ok, facts} end]}],
      options
    )

    {_, _, sql} =
      Ritmica.QueryProbe.capture(fn -> Spaces.service_options(org, [b, second]) end, self())

    refute Enum.any?(sql, &(&1.sql =~ "service_branches"))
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
      assert {:ok, ^page} = Rooms.page(ctx, network, ref)
      assert {:ok, %{^ref => ^page}} = Rooms.batch(ctx, rooms(:location_spaces), [ref])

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
      assert {:ok, compatible} = Rooms.page(location, rooms(:compatible_spaces), {:service, id})
      assert compatible == groups[{:service, id}]
      assert length(groups[{:service, future.id}].items) == if(l == b, do: 1, else: 0)
      [r] = local.options[l]
      {:ok, explicit} = Rooms.page(location, rooms(:explicit_services), {:space, r.id})

      assert {:ok, ^explicit} =
               Rooms.page(location, rooms(:network_explicit_services, :network), {:space, r.id})

      space = {:space, r.id}

      for query <- [rooms(:explicit_services), rooms(:network_explicit_services, :network)] do
        assert {:ok, %{^space => ^explicit}} = Rooms.batch(location, query, [space])
      end

      assert Enum.map(explicit.items, & &1.target) == Enum.map(r.service_ids, &{:service, &1})
    end

    assert {:error, :not_found} =
             Rooms.batch(ctx, network, [{:location, 9_223_372_036_854_775_807} | refs])

    assert {:error, :invalid_input} = Rooms.batch(ctx, network, List.duplicate(hd(refs), 101))
    assert {:error, :unsupported_operation} = Rooms.count(ctx, network, hd(refs))
    assert {:error, :forbidden} = Spaces.Relations.read(%{}, %{})

    assert {:error, :forbidden} =
             Spaces.Relations.read(ctx, %{
               key: {:spaces, :network_spaces},
               operation: {:count, hd(refs)}
             })
  end

  test "hidden placements and empty locations", %{s: s, a: a, o: o, b: b, id: id, second: c} do
    other = add_branch(s, "Empty")
    {:ok, _} = Catalog.replace_assignments(a, o, :service, id, [b, c, other.id], :any, nil)
    {:ok, _} = Organizations.update_branch(a, o, other.id, %{booking_visible: false})
    {:ok, _} = Catalog.set_branch_visibility(a, o, b, :service, id, false)
    {:ok, _} = Catalog.set_branch_visibility(a, o, b, :category, s.service.category_id, false)

    for _ <- 1..2 do
      assert {:ok, places} = Catalog.service_placements(a, o, id, :network)
      assert %{service_visible: false, category_visible: false, people: [_]} = places[b]
      assert %{location_visible: false, people: [], staff_readable: true} = places[other.id]

      for location <- [b, other.id] do
        assert {:ok, local} = Catalog.service_placements(a, o, id, location)
        assert local == Map.take(places, [location])
      end
    end
  end

  test "network access cannot reveal staff or grant the reverse operation", %{
    s: s,
    o: o,
    b: b,
    id: id,
    ctx: ctx
  } do
    editor = account("Editor")
    grant(s.owner, s.org, editor, :admin, [], all_branches: true)
    flags = %{"network_catalog" => true, "catalog" => false, "edit_branch" => false}
    {:ok, :admin} = Ritmica.Identity.update_role(s.operator.id, o, :admin, flags, :any)
    ctx = put_in(ctx.cursor_scope.actor, editor.id)

    for _ <- 1..2 do
      assert {:ok, %{^id => _}} = Catalog.assignments(editor.id, o, :service)
      assert {:ok, places} = Catalog.service_placements(editor.id, o, id, :network)

      for {_, place} <- places do
        refute place.staff_readable
        assert place.people == []
        refute Map.has_key?(place, :count)
      end

      assert {:error, _} = Catalog.service_placements(editor.id, o, id, b)
      assert {:error, _} = Catalog.list_offerings(editor.id, o, b)
      assert {:error, _} = Catalog.performer_assignments(editor.id, o)
      assert {:error, _} = Catalog.branch_service_definitions(editor.id, o, b)
      assert {:error, _} = Catalog.branch_performers(editor.id, o, b)
    end

    assert {:ok, %{items: cards}} =
             CatalogRead.page(ctx, q(:service_placements, :network), {:service, id})

    assert length(cards) == 2

    assert Enum.all?(
             cards,
             &(&1.fields.staff_readable == false and not Map.has_key?(&1.fields, :people))
           )

    assert {:error, :not_found} =
             CatalogRead.page(ctx, q(:service_performers, :network), {:service, id})

    assert {:error, :forbidden} =
             CatalogRead.page(ctx, q(:local_service_performers), {:service, id})

    assert {:error, :forbidden} = CatalogRead.page(ctx, q(:location_performers), {:location, b})
    assert {:error, :forbidden} = CatalogRead.page(ctx, q(:location_offerings), {:location, b})
    assert {:error, :forbidden} = Rooms.page(ctx, rooms(:location_spaces), {:location, b})
  end

  test "command projections cannot be opened with a panel context", %{ctx: ctx, b: b, s: s} do
    category = {:category, s.service.category_id}

    for {key, source} <- [
          {:service_locations, {:service, s.service.id}},
          {:performer_locations, {:performer, 1}},
          {:category_locations, category},
          {:category_assignments, category}
        ] do
      assert {:error, :forbidden} =
               Sets.load(CatalogRead, ctx, {:catalog, key}, :grouped, [source])

      assert {:error, _} = CatalogRead.exists?(ctx, q(key, :network), source, {:location, b})
    end

    assert {:error, :forbidden} =
             CatalogRead.count(ctx, q(:category_services, :network), category)
  end

  test "dismissed staff require the explicit filter", %{a: a, o: o, b: b, p: p, ctx: ctx} do
    {:ok, _} = Ritmica.Identity.dismiss_staff(a, o, {:performer, p})
    assert {:ok, %{items: []}} = CatalogRead.page(ctx, q(:location_performers), {:location, b})
    query = Map.put(q(:location_performers), :filters, %{include_dismissed: true})

    assert {:ok, %{items: [%{target: {:performer, ^p}}]}} =
             CatalogRead.page(ctx, query, {:location, b})
  end

  @tag timeout: 120_000
  test "one authorization per batch at 1, 10 and 100 and no truncation of network pairs", %{
    a: a,
    o: o,
    b: b,
    id: id,
    second: other,
    s: s,
    ctx: ctx
  } do
    ids = [
      id
      | for i <- 2..101 do
          {:ok, service} =
            Catalog.create_service(a, o, %{name: "Услуга #{i}", duration_minutes: 30})

          {:ok, _} = Catalog.replace_assignments(a, o, :service, service.id, [b], :any, nil)
          performer(%{s | service: service}, "Person #{i}")
          service.id
        end
    ]

    counts =
      for n <- [1, 10, 100] do
        refs = Enum.map(Enum.take(ids, n), &{:service, &1})

        {{:ok, groups}, _, sql} =
          Ritmica.QueryProbe.capture(
            fn ->
              Rooms.batch(ctx, rooms(:compatible_spaces), refs)
            end,
            self()
          )

        assert map_size(groups) == n
        for ref <- refs, do: assert(%{items: [%{origin: %{kind: :rule}}]} = groups[ref])
        length(sql)
      end

    assert [count] = Enum.uniq(counts)
    assert count <= 11

    {:ok, pairs} =
      Sets.load(CatalogRead, ctx, {:catalog, :service_assignments}, :grouped, [{:company, o}])

    expected = [
      {:service_assignment, {id, other}} | Enum.map(ids, &{:service_assignment, {&1, b}})
    ]

    assert pairs[{:company, o}] == Enum.sort(expected)

    for read <- [
          fn -> Catalog.branch_service_definitions(a, o, b) end,
          fn -> Catalog.branch_performers(a, o, b) end,
          fn -> Catalog.assignments(a, o, :service) end,
          fn -> Catalog.performer_assignments(a, o) end
        ] do
      {:ok, old} = read.()
      assert Enum.count(old) == 101
      assert {:ok, ^old} = read.()
    end

    read = fn -> Catalog.list_offerings(a, o, b) end
    {:ok, offerings} = read.()
    assert length(offerings) == 101
    assert {:ok, ^offerings} = read.()
    query = q(:location_offerings)
    {:ok, first} = CatalogRead.page(ctx, query, {:location, b}, limit: 100)
    assert is_binary(first.next)

    assert {:ok, %{items: [last], next: nil}} =
             CatalogRead.page(ctx, query, {:location, b}, limit: 100, after: first.next)

    assert Enum.map(first.items ++ [last], & &1.target) ==
             Enum.map(offerings, &{:offering, &1.id})

    {:ok, legacy} = Catalog.branch_service_definitions(a, o, b)
    {:ok, first} = CatalogRead.page(ctx, q(:location_services), {:location, b}, limit: 30)
    assert is_binary(first.next)

    {:ok, last} =
      CatalogRead.page(ctx, q(:location_services), {:location, b}, limit: 100, after: first.next)

    assert is_nil(last.next)

    assert Enum.map(first.items ++ last.items, & &1.target) ==
             Enum.map(legacy, &{:service, &1.id})
  end

  test "an obsolete explicit row cannot leak a second reason in all-services mode", %{
    a: a,
    o: o,
    b: b,
    id: id,
    ctx: ctx
  } do
    {:ok, [room]} = Spaces.list_spaces(a, o, b)
    # Model a stale link left by an older writer. This space is currently in all mode.
    Repo.query!(
      "INSERT INTO org_#{o}.branch_space_services(organization_id,branch_id,space_id,service_id) VALUES ($1,$2,$3,$4)",
      [o, b, room.id, id]
    )

    source = {:service, id}
    assert {:ok, groups} = Rooms.batch(ctx, rooms(:compatible_spaces), [source, source])

    assert %{origin: %{kind: :mixed}, items: [%{origin: %{kind: :rule}, target: target}]} =
             groups[source]

    assert target == {:space, room.id}
    assert {:ok, %{items: []}} = Rooms.page(ctx, rooms(:explicit_services), target)

    assert {:error, :not_found} =
             Rooms.batch(ctx, rooms(:compatible_spaces), [
               source,
               {:service, 9_223_372_036_854_775_807}
             ])

    assert [[1]] ==
             Repo.query!(
               "SELECT count(*) FROM org_#{o}.branch_space_services WHERE space_id=$1 AND service_id=$2",
               [room.id, id]
             ).rows
  end

  test "adapter failures, scope isolation and untrusted handler calls", %{
    a: a,
    o: o,
    b: b,
    id: id,
    ctx: ctx
  } do
    read = fn -> Catalog.branch_service_definitions(a, o, b) end
    assert {:ok, _} = expected = read.()
    assert ^expected = Ritmica.RelationRead.observe(fn _ -> raise "offline" end, read)

    observer = fn event -> send(self(), {:completed, event}) end

    Ritmica.RelationRead.observe(observer, fn ->
      assert ^expected = read.()

      assert_received {:completed,
                       %{key: {:catalog, :location_services}, result: :ok, items: 1} = event}

      assert Enum.sort(Map.keys(event)) == ~w(action duration_us inputs items key result version)a
    end)

    for mod <- [Catalog.Relations, Spaces.Relations, Ritmica.CRM.Relations] do
      assert {:error, :forbidden} =
               mod.read(%{projection: make_ref()}, %{
                 key: {:catalog, :location_services},
                 operation: {:page, {:location, b}, 100, nil}
               })
    end

    assert {:error, :forbidden} = Catalog.Relations.load_set(%{projection: make_ref()}, %{})

    assert {:error, :invalid_relation} =
             CatalogRead.page(ctx, rooms(:location_spaces), {:location, b})

    assert {:error, :unsupported_operation} =
             Sets.load(CatalogRead, ctx, {:catalog, :service_placements}, :grouped, [
               {:service, id}
             ])

    outsider = account().id

    for fun <- [
          fn -> Catalog.assignments(outsider, o, :service) end,
          fn -> Catalog.service_space_options(outsider, o, :network) end,
          fn -> Catalog.service_placements(outsider, o, id, :network) end,
          fn -> Catalog.branch_performers(a, o, 9_223_372_036_854_775_807) end
        ] do
      assert {:error, _} = error = fun.()
      assert ^error = fun.()
    end
  end

  test "in-memory chunks reject duplicate boundaries, bad fields and partial success" do
    alias Ritmica.RelationRead
    cards = for id <- 1..201, do: %{target: {:performer, id}, fields: %{name: "Имя"}}

    run = fn rows ->
      RelationRead.pages(CatalogRead, q(:location_performers), {:location, 1}, rows)
    end

    pairs = for id <- 1..2001, do: {:service_assignment, {id, 1}}

    groups = fn refs ->
      RelationRead.grouped(CatalogRead, {:catalog, :service_assignments}, {:company, 1}, refs)
    end

    RelationRead.observe(
      fn event -> send(self(), {event.action, event.items, event.result}) end,
      fn ->
        assert :ok = run.(cards)
        assert_received {:page, 100, :ok}
        assert_received {:page, 100, :ok}
        assert_received {:page, 1, :ok}
        assert :ok = run.([])
        assert_received {:page, 0, :ok}
        assert {:error, :invalid_reply} = run.(cards ++ [hd(cards)])

        assert {:error, :invalid_reply} =
                 run.(List.update_at(cards, -1, &put_in(&1.fields.name, 123)))

        assert_received {:page, 0, :invalid_reply}
        assert :ok = groups.(pairs)
        assert_received {:grouped, 2000, :ok}
        assert_received {:grouped, 1, :ok}
        assert {:error, :invalid_reply} = groups.(pairs ++ [hd(pairs)])
      end
    )
  end
end

defmodule Ritmica.CRM.RelationsTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{CRM, Customers, Organizations}
  alias Ritmica.CRM.RelationDirectory, as: Directory

  setup do
    s = provisioned_studio("relations-crm")
    a = s.owner.id
    o = s.org.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])
    {:ok, _} = Customers.create(a, o, s.branch.id, %{name: "Client", phone: "+79980000001"})
    {:ok, _} = Customers.create(a, o, s.branch.id, %{name: "Иван", phone: "+79980000002"})
    {:ok, live} = CRM.save_segment(a, o, "Live", %{"stage" => "new"})
    {:ok, saved} = CRM.create_segment(a, o, "Saved", "", %{"stage" => "new"}, true)
    ctx = %{cursor_scope: %{actor: a, company: o, channel: :panel, permissions: :owner}}
    %{studio: s, a: a, o: o, live: live.id, saved: saved.id, ctx: ctx}
  end

  defp q(key), do: %{key: {:crm, key}, scope: :company}

  test "directory preserves absent counts and grouped visible totals", %{
    a: a,
    o: o,
    ctx: ctx,
    live: live,
    saved: saved
  } do
    {:ok, old} = CRM.segment_directory(a, o)
    assert old.counts == %{saved => 3}
    {:ok, page} = Directory.page(ctx, q(:company_segments), {:company, o})

    assert [
             %{target: {:segment, ^live}, fields: first},
             %{target: {:segment, ^saved}, fields: second}
           ] = page.items

    refute Map.has_key?(first, :count)
    assert second.count == 3
    assert {:error, :forbidden} = Directory.page(ctx, q(:company_segments), {:company, o + 1})
  end

  test "live and calculated memberships match legacy orders, filtered totals and full continuation",
       %{
         a: a,
         o: o,
         live: live,
         saved: saved,
         ctx: ctx
       } do
    for {id, kind} <- [{live, :rule}, {saved, :snapshot}],
        {key, order} <- [
          segment_customers: :id,
          segment_customers_by_name: :name,
          segment_customers_newest: :newest
        ],
        {term, n} <- [{"", 3}, {"Client", 2}, {"Иван", 1}, {"нет", 0}] do
      ref = {:segment, id}
      query = Map.put(q(key), :filters, %{name: term})
      {:ok, old} = CRM.segment_members(a, o, id, 20, 0, order, term)
      assert old.total == 3 and old.matched == n
      assert {:ok, %{value: ^n, origin: %{kind: ^kind}}} = Directory.count(ctx, query, ref)
      {:ok, page} = Directory.page(ctx, query, ref, limit: 1)

      assert page.origin.kind == kind
      assert length(page.items) == min(n, 1)

      rest =
        if page.next do
          assert {:error, :invalid_cursor} =
                   Directory.page(ctx, put_in(query.filters.name, "other"), ref, after: page.next)

          {:ok, tail} = Directory.page(ctx, query, ref, after: page.next)
          assert tail.origin == page.origin
          assert {:ok, ^tail} = Directory.page(ctx, query, ref, after: page.next)
          tail.items
        else
          []
        end

      assert page.items ++ rest ==
               Enum.map(old.rows, &%{target: {:customer, &1.id}, fields: %{name: &1.name}})
    end

    ref = {:segment, live}
    assert {:error, :unsupported_operation} = Directory.batch(ctx, q(:segment_customers), [ref])

    assert {:error, _} =
             Directory.count(
               put_in(ctx.cursor_scope.actor, account().id),
               q(:segment_customers),
               ref
             )
  end

  test "replacement invalidates continuation even when the timestamp is unchanged", %{
    a: a,
    o: o,
    saved: id,
    ctx: ctx
  } do
    {:ok, before} = CRM.segment_members(a, o, id, 20, 0)
    query = q(:segment_customers)
    ref = {:segment, id}
    {:ok, first} = Directory.page(ctx, query, ref, limit: 1)
    assert %{kind: :snapshot, revision: revision, calculated_at: time} = first.origin
    assert {:ok, ^revision} = Ecto.UUID.cast(revision)
    assert {:ok, %{origin: origin}} = Directory.count(ctx, query, ref)
    assert origin == first.origin
    {:ok, refreshed} = CRM.update_segment(a, o, id, :refresh)
    refute refreshed.snapshot_revision == revision

    Repo.query!("UPDATE org_#{o}.customer_segments SET calculated_at=$1 WHERE id=$2", [
      DateTime.to_naive(time),
      id
    ])

    {:ok, second} = Directory.page(ctx, query, ref)
    assert second.origin.calculated_at == time
    refute second.origin.revision in [revision, refreshed.snapshot_revision]
    assert {:error, :invalid_cursor} = Directory.page(ctx, query, ref, after: first.next)
    assert {:ok, ^before} = CRM.segment_members(a, o, id, 20, 0)
    {:ok, _} = CRM.update_segment(a, o, id, :disable)
    assert {:error, :not_found} = Directory.count(ctx, q(:segment_customers), {:segment, id})
    assert {:ok, %{rows: []}} = CRM.segment_members(a, o, id, 20, 0)
    assert {:error, :forbidden} = CRM.Relations.read(%{}, %{})

    assert {:error, :forbidden} =
             CRM.Relations.read(ctx, %{
               key: {:crm, :segment_customers},
               operation: {:grouped, [ref]},
               filters: %{name: ""}
             })
  end

  test "a live cursor cannot cross a calculation and a reverted refresh preserves the snapshot",
       %{a: a, o: o, live: live, ctx: ctx} do
    query = q(:segment_customers)
    ref = {:segment, live}
    {:ok, first} = Directory.page(ctx, query, ref, limit: 1)
    assert first.origin == %{kind: :rule}
    {:ok, calculated} = CRM.update_segment(a, o, live, :refresh)
    assert {:error, :invalid_cursor} = Directory.page(ctx, query, ref, after: first.next)
    {:ok, old} = Directory.page(ctx, query, ref)
    assert old.origin.revision == calculated.snapshot_revision

    assert {:error, :revert} =
             Repo.transact(fn ->
               {:ok, changed} = CRM.update_segment(a, o, live, :refresh)
               refute changed.snapshot_revision == calculated.snapshot_revision
               {:error, :revert}
             end)

    assert {:ok, ^old} = Directory.page(ctx, query, ref)
    {:ok, rule} = CRM.save_segment(a, o, "Live", %{"stage" => "new"})
    assert is_nil(rule.snapshot_revision)
    assert {:ok, %{origin: %{kind: :rule}}} = Directory.count(ctx, query, ref)
  end

  test "old after_id works across both switches, including repeated names and empty tails", %{
    a: a,
    o: o,
    live: live,
    saved: saved
  } do
    for id <- [live, saved],
        sort <- [:id, :name, :newest],
        term <- [nil, "Client", "нет", {"Client", "new"}, {"Client", "lost"}] do
      read = fn groups, cursor ->
        Ritmica.RelationRead.during(groups, fn event -> send(self(), {:relix, event}) end, fn ->
          CRM.segment_members(a, o, id, 1, cursor, sort, term)
        end)
      end

      assert {:ok, first} = read.([], 0)
      assert {:ok, ^first} = read.([:c], 0)

      if is_tuple(term) do
        assert first.total == 3
        assert first.matched == if(elem(term, 1) == "new", do: 2, else: 0)
      end

      if first.next do
        assert {:ok, tail} = read.([:c], first.next)
        assert {:ok, ^tail} = read.([], first.next)
      end
    end

    for key <- [:segment_customers, :segment_customers_by_name, :segment_customers_newest],
        action <- [:page, :count] do
      assert_received {:relix, %{key: {:crm, ^key}, action: ^action, version: 1, result: :ok}}
    end

    foreign = account().id

    for call <- [
          fn -> CRM.segment_members(foreign, o, saved, 20, 0) end,
          fn -> CRM.segment_members(a, o, saved, 20, -1) end,
          fn -> CRM.segment_members(a, o, saved, 20, 0, :name, String.duplicate("x", 161)) end
        ] do
      assert {:error, _} = failure = call.()
      assert ^failure = Ritmica.RelationRead.during([:c], nil, call)
    end
  end

  test "changing a category affects live membership immediately and snapshots only on refresh",
       %{a: a, o: o, studio: s, ctx: ctx} do
    {:ok, category} = CRM.save_category(a, o, "Morning")
    {:ok, segment} = CRM.save_segment(a, o, "Dynamic", %{"category_id" => category.id})
    ref = {:segment, segment.id}
    query = q(:segment_customers)
    id = s.customer.id

    check = fn expected, origin ->
      assert {:ok, %{items: items, origin: ^origin}} = Directory.page(ctx, query, ref)
      assert Enum.map(items, & &1.target) == expected
      assert {:ok, %{origin: ^origin, value: count}} = Directory.count(ctx, query, ref)
      assert count == length(expected)

      for groups <- [[:a, :s, :p], [:c], [:a, :s, :p, :c], [:a, :s, :p], [:a, :s, :p, :c]] do
        Ritmica.RelationRead.during(groups, nil, fn ->
          assert {:ok, rows} = CRM.segment_members(a, o, segment.id)
          assert Enum.map(rows, &{:customer, &1.id}) == expected
          assert {:ok, dir} = CRM.segment_directory(a, o)
          assert dir.counts[segment.id] == if(origin.kind == :snapshot && count > 0, do: count)
        end)
      end
    end

    check.([], %{kind: :rule})
    {:ok, _} = CRM.assign_category(a, o, id, nil, category.id)
    check.([{:customer, id}], %{kind: :rule})
    {:ok, first} = CRM.update_segment(a, o, segment.id, :refresh)
    origin = snapshot(first)
    {:ok, _} = CRM.assign_category(a, o, id, category.id, nil)
    check.([{:customer, id}], origin)
    {:ok, second} = CRM.update_segment(a, o, segment.id, :refresh)
    refute first.snapshot_revision == second.snapshot_revision
    check.([], snapshot(second))
  end

  defp snapshot(segment) do
    %{kind: :snapshot, calculated_at: segment.calculated_at, revision: segment.snapshot_revision}
  end

  test "current branch and purchase permissions restrict stored members and counts",
       %{studio: s, a: a, o: o, saved: saved, ctx: ctx} do
    other = add_branch(s)
    {:ok, _} = Customers.create(a, o, other.id, %{name: "Outside", phone: "+79980000003"})
    {:ok, _} = CRM.update_segment(a, o, saved, :refresh)

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, o, [:crm, :payments, :passes_and_gift_cards])

    criteria = %{"turnover" => %{"currency" => "RUB", "min_minor" => 0, "max_minor" => 100}}
    {:ok, restricted} = CRM.create_segment(a, o, "Restricted", "", criteria, true)
    desk = account("Reader")
    grant(s.owner, s.org, desk, :admin, [s.branch])

    {:ok, :admin} =
      Ritmica.Identity.update_role(
        s.operator.id,
        o,
        :admin,
        %{"crm" => true, "finance" => false},
        :any
      )

    reader = %{ctx | cursor_scope: %{ctx.cursor_scope | actor: desk.id, permissions: :admin}}
    query = q(:segment_customers)
    assert {:ok, %{value: 4}} = Directory.count(ctx, query, {:segment, saved})
    assert {:ok, %{value: 3}} = Directory.count(reader, query, {:segment, saved})
    assert {:error, :forbidden} = Directory.page(reader, query, {:segment, restricted.id})

    Ritmica.RelationRead.during([:c], nil, fn ->
      assert {:ok, dir} = CRM.segment_directory(desk.id, o)
      assert dir.counts == %{saved => 3}
      refute Enum.any?(dir.segments, &(&1.id == restricted.id))
      assert {:error, :forbidden} = CRM.segment_members(desk.id, o, restricted.id)

      assert {:ok, %{total: 3, matched: 0}} =
               CRM.segment_members(desk.id, o, saved, 5, 0, :id, "Outside")
    end)
  end

  test "membership cannot be changed by pair commands", %{saved: saved, studio: s} do
    for key <- [:segment_customers, :segment_customers_by_name, :segment_customers_newest],
        action <- [{:attach, :preserve}, :detach] do
      {:ok, question} = Relix.Relations.lookup(Directory, {:crm, key})

      command = %{
        key: question.key,
        from: {:segment, saved},
        to: {:customer, s.customer.id},
        action: action
      }

      assert {:error, :unsupported_operation} = Relix.Relations.Direct.prepare(question, command)
    end
  end

  test "full member lists validate more than one page without extra queries",
       %{a: a, o: o, live: live, studio: s} do
    Repo.query!(
      """
      INSERT INTO org_#{o}.customers (organization_id, branch_id, name, stage, inserted_at, updated_at)
      SELECT $1, $2, 'Client', 'new', now(), now() FROM generate_series(1, 98)
      """,
      [o, s.branch.id]
    )

    read = fn groups ->
      Ritmica.RelationRead.during(groups, fn e -> send(self(), e.action) end, fn ->
        Ritmica.QueryProbe.capture(fn -> CRM.segment_members(a, o, live) end, self())
      end)
    end

    {{:ok, rows}, _, before} = read.([])
    assert length(rows) == 101
    {{:ok, ^rows}, _, current} = read.([:c])
    assert length(current) == length(before)
    assert_received :page
    assert_received :page
    assert_received :count
  end
end

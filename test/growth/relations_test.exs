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
    %{a: a, o: o, live: live.id, saved: saved.id, ctx: ctx}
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

      rest =
        if page.next do
          assert {:error, :invalid_cursor} =
                   Directory.page(ctx, put_in(query.filters.name, "other"), ref, after: page.next)

          {:ok, tail} = Directory.page(ctx, query, ref, after: page.next)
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
    for id <- [live, saved], sort <- [:id, :name, :newest], term <- [nil, "Client", "нет"] do
      read = fn groups, cursor ->
        Ritmica.RelationRead.during(groups, fn event -> send(self(), {:relix, event}) end, fn ->
          CRM.segment_members(a, o, id, 1, cursor, sort, term)
        end)
      end

      assert {:ok, first} = read.([], 0)
      assert {:ok, ^first} = read.([:c], 0)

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
end

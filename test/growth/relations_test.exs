defmodule Ritmica.CRM.RelationsTest do
  use Ritmica.DataCase, async: true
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

  test "live membership matches legacy orders, filtered totals and full continuation", %{
    a: a,
    o: o,
    live: id,
    ctx: ctx
  } do
    ref = {:segment, id}

    for {key, order} <- [
          segment_customers: :id,
          segment_customers_by_name: :name,
          segment_customers_newest: :newest
        ],
        {term, n} <- [{"", 3}, {"Client", 2}, {"Иван", 1}, {"нет", 0}] do
      query = Map.put(q(key), :filters, %{name: term})
      {:ok, old} = CRM.segment_members(a, o, id, 20, 0, order, term)
      assert old.total == 3 and old.matched == n
      assert {:ok, %{value: ^n, origin: %{kind: :rule}}} = Directory.count(ctx, query, ref)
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

    assert {:error, :unsupported_operation} = Directory.batch(ctx, q(:segment_customers), [ref])

    assert {:error, _} =
             Directory.count(
               put_in(ctx.cursor_scope.actor, account().id),
               q(:segment_customers),
               ref
             )
  end

  test "calculated membership without an independent revision fails closed", %{
    a: a,
    o: o,
    saved: id,
    ctx: ctx
  } do
    {:ok, before} = CRM.segment_members(a, o, id, 20, 0)
    assert {:error, :unavailable} = Directory.page(ctx, q(:segment_customers), {:segment, id})
    assert {:ok, ^before} = CRM.segment_members(a, o, id, 20, 0)
    {:ok, _} = CRM.update_segment(a, o, id, :disable)
    assert {:error, :not_found} = Directory.count(ctx, q(:segment_customers), {:segment, id})
    assert {:ok, %{rows: []}} = CRM.segment_members(a, o, id, 20, 0)
    assert {:error, :forbidden} = CRM.Relations.read(%{}, %{})
  end
end

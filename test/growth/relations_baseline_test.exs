defmodule Ritmica.RelationsBaselineTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{CRM, Customers, Organizations}

  test "tenant-local ids, snapshot, live audience and disabled membership stay separate" do
    x = provisioned_studio("relations-left")
    y = provisioned_studio("relations-right")
    assert x.customer.id == y.customer.id
    assert x.org.id != y.org.id
    a = x.owner.id
    o = x.org.id
    criteria = %{"stage" => "new"}

    for s <- [x, y] do
      {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:crm])
    end

    {:ok, frozen} = CRM.create_segment(a, o, "Snapshot", "", criteria, true)
    {:ok, other} = CRM.create_segment(y.owner.id, y.org.id, "Other", "", criteria, true)
    assert frozen.id == other.id
    assert {:error, _} = CRM.segment_members(y.owner.id, o, frozen.id)
    {:ok, live} = CRM.save_segment(a, o, "Live", criteria)
    {:ok, off} = CRM.create_segment(a, o, "Disabled", "", criteria, false)
    assert {:ok, []} = CRM.segment_members(a, o, off.id)
    assert {:error, :disabled} = CRM.update_segment(a, o, off.id, :refresh)
    check_page(a, o, off.id, [])

    ids =
      Enum.reduce(1..101, [], fn n, ids ->
        id =
          if n == 1 do
            x.customer.id
          else
            {:ok, customer} =
              Customers.create(a, o, x.branch.id, %{
                name: "Client",
                phone: "+7998" <> String.pad_leading(to_string(n), 7, "0")
              })

            customer.id
          end

        expected = ids ++ [id]
        if n in [1, 20, 21, 100, 101], do: check_page(a, o, live.id, expected)
        expected
      end)

    check_page(a, o, frozen.id, [x.customer.id])
    check_page(y.owner.id, y.org.id, other.id, [y.customer.id])
    assert {:ok, all} = CRM.segment_members(a, o, live.id)
    assert Enum.sort(Enum.map(all, & &1.id)) == ids
    assert {:error, :invalid_filters} = CRM.segment_members(a, o, live.id, 101, 0)
    assert {:error, :invalid_filters} = CRM.segment_members(a, o, live.id, 20, -1)
    missing = List.last(ids) + 1
    assert {:ok, %{rows: []}} = CRM.segment_members(a, o, live.id, 20, missing, :name)
    assert {:ok, page} = CRM.segment_members(a, o, live.id, 20, missing, :newest)
    assert Enum.map(page.rows, & &1.id) == Enum.take(Enum.reverse(ids), 20)
    {:ok, _} = CRM.update_segment(a, o, frozen.id, :disable)
    check_page(a, o, frozen.id, [])
  end

  defp check_page(a, o, segment, ids) do
    for limit <- [20, 100], sort <- [:id, :name, :newest] do
      expected = if sort == :newest, do: Enum.reverse(ids), else: ids
      assert {:ok, page} = CRM.segment_members(a, o, segment, limit, 0, sort)
      assert page.total == length(ids)
      assert page.matched == length(ids)
      assert Enum.map(page.rows, & &1.id) == Enum.take(expected, limit)
      assert page.next == if(length(ids) > limit, do: Enum.at(expected, limit - 1))

      if page.next do
        assert {:ok, rest} = CRM.segment_members(a, o, segment, limit, page.next, sort)
        assert Enum.map(rest.rows, & &1.id) == Enum.slice(expected, limit, limit)
      end
    end
  end
end

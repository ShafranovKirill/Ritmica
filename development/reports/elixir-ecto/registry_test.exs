defmodule Ritmica.RegistryProbeTest do
  use ExUnit.Case, async: false
  import Ritmica.TestFixtures
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Repo, Organizations, QueryProbe}
  alias Ritmica.Reports.Analytics

  @moduletag timeout: 300_000
  setup do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true, ownership_timeout: 300_000)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
  end

  test "public catalog flag without a released form" do
    op = operator()

    for type <- [:legacy, :studio], i <- 1..30 do
      slug = "probe-#{type}-#{i}"
      s = if type == :legacy, do: business(op, slug), else: provisioned_business(slug)
      Repo.update!(Ecto.Changeset.change(s.org, catalog_public: true))

      if i in [1, 10, 30] do
        page =
          measure({type, i}, fn -> Organizations.operator_page(op.id, "probe-#{type}-", 1) end)

        assert length(page.rows) == i
        assert Enum.all?(page.rows, &(&1.branch == "Main" and is_nil(&1.published_url)))

        assert Enum.map(page.rows, & &1.name) ==
                 Enum.sort(for n <- 1..i, do: "probe-#{type}-#{n}")
      end
    end
  end

  test "full utilization totals across pages" do
    s = studio("probe-utilization")
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])

    for i <- 1..10 do
      b = if i == 1, do: s.branch, else: add_branch(s, "Branch #{i}")
      local = %{s | branch: b}
      shift(local, performer(local, "Trainer #{i}"))

      if i in [1, 10] do
        read = fn opts ->
          Analytics.read(
            s.owner.id,
            s.org.id,
            {:network, :all},
            s.day,
            Date.add(s.day, 34),
            Map.put(opts, :detail, :utilization)
          )
        end

        page = measure({:utilization, i}, fn -> read.(%{}) end)
        assert page.totals.scheduled_minutes == i * 5 * 720
        assert {:ok, second} = read.(%{cursor: page.detail.next})
        assert second.totals == page.totals
        key = &{Date.to_gregorian_days(&1.day), &1.branch_id}
        rows = Enum.map(page.detail.rows ++ second.detail.rows, key)
        assert rows == Enum.sort(Enum.uniq(rows))
      end
    end
  end

  defp measure(label, fun) do
    assert {:ok, result} = fun.()

    samples =
      for _ <- 1..11 do
        {{:ok, ^result}, ms, qs} = QueryProbe.capture(fun, self())
        {ms, length(qs), Enum.sum_by(qs, & &1.rows)}
      end

    IO.inspect({label, Enum.at(Enum.sort(samples), 5)}, label: "E10")
    result
  end
end

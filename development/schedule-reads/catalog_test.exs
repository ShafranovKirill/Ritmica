defmodule Ritmica.CatalogBurstTest do
  use ExUnit.Case, async: false
  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.{Repo, Publication, ReadProfile, QueryProbe}

  test "50 readers start on a cold published revision" do
    assert Repo.config()[:database] == "ritmica_test"

    s =
      Sandbox.unboxed_run(Repo, fn ->
        s = ReadProfile.managed(:pro, "burst-#{System.system_time(:microsecond)}")
        ReadProfile.publish(s)
        ReadProfile.populate(s, 1..1)
        s
      end)

    parent = self()

    :telemetry.attach(
      parent,
      [:ritmica, :publication, :catalog_wait],
      &__MODULE__.waited/4,
      parent
    )

    on_exit(fn -> :telemetry.detach(parent) end)

    tasks =
      for _ <- 1..50 do
        Task.async(fn ->
          send(parent, :ready)

          receive do
            :start -> :ok
          end

          :timer.tc(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              Publication.with_version(
                s.org.slug,
                {:catalog_read,
                 fn org, _, _ ->
                   Publication.scenario_catalog(org.id, org.slug)
                 end}
              )
            end)
          end)
        end)
      end

    for _ <- tasks, do: assert_receive(:ready, 5000)

    {results, _, qs} =
      QueryProbe.capture(fn ->
        Enum.each(tasks, &send(&1.pid, :start))
        Task.await_many(tasks, 15000)
      end)

    assert [{:ok, %{offerings: [_ | _]}}] = Enum.uniq_by(Enum.map(results, &elem(&1, 1)), & &1)
    times = Enum.sort(Enum.map(results, &elem(&1, 0)))
    builds = Enum.count(qs, &String.contains?(&1.sql, "branch_category_settings"))

    IO.inspect({builds, Enum.at(times, 47), List.last(times), length(qs)},
      label: "builds p95_us max_us sql"
    )

    assert builds == 1
    messages = elem(Process.info(self(), :messages), 1)
    refute Enum.any?(messages, &match?({:waited, _, true}, &1))
    waits = for {:waited, us, false} <- messages, do: us
    IO.inspect(Enum.sort(waits), label: "waits_us", charlists: :as_lists)

    cache = Ritmica.Publication.PublicCache
    key = make_ref()

    pid =
      spawn(fn ->
        :leader = GenServer.call(cache, {:claim, key})
        send(parent, :claimed)

        receive do
          :fail -> exit(:leader_failed)
        end
      end)

    assert_receive :claimed
    monitor = Process.monitor(pid)
    assert :busy = GenServer.call(cache, {:claim, key})
    send(pid, :fail)
    assert_receive {:DOWN, ^monitor, _, _, :leader_failed}
    assert :retry = GenServer.call(cache, {:await, key})
    assert :leader = GenServer.call(cache, {:claim, key})
    GenServer.cast(cache, {:release, key, self()})

    read = fn ->
      Publication.with_version(
        s.org.slug,
        {:catalog_read,
         fn org, _, _ ->
           Publication.scenario_catalog(org.id, org.slug)
         end}
      )
    end

    Sandbox.unboxed_run(Repo, fn ->
      :ok = Supervisor.terminate_child(Ritmica.Supervisor, cache)

      try do
        assert {:ok, %{offerings: [_ | _]}} = read.()
      after
        {:ok, _} = Supervisor.restart_child(Ritmica.Supervisor, cache)
      end

      assert {:ok, %{offerings: [o]}} = read.()

      {:ok, _} =
        Ritmica.Catalog.put_offering(
          s.owner.id,
          s.org.id,
          s.branch.id,
          o.performer.id,
          s.service.id,
          %{price_minor: 190_000, public: true}
        )

      assert {:ok, %{offerings: [%{price_minor: 190_000}]}} = read.()
      assert {:ok, _} = Publication.unpublish(s.operator.id, s.org.id)
      assert {:error, _} = read.()
    end)
  end

  def waited(_, %{microseconds: us}, _, parent),
    do: send(parent, {:waited, us, Repo.in_transaction?()})
end

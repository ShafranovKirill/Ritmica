defmodule Ritmica.AvailabilityRebuildTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Ritmica.SchedulingFixtures
  alias Ritmica.Repo

  alias Ritmica.Scheduling.{
    AvailabilityBuild,
    AvailabilityScope,
    AvailabilityRecovery,
    Projection
  }

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, isolation: "REPEATABLE READ")
  end

  test "rejects foreign, malformed and unbounded work" do
    s = studio()
    other = studio("other-rebuild")
    args = %{"version" => 2, "organization_id" => s.org.id, "branch_id" => s.branch.id}

    for bad <- [
          Map.put(args, "first_day", "2028-01-01"),
          %{args | "version" => 1},
          %{args | "branch_id" => other.branch.id},
          %{args | "organization_id" => 0}
        ] do
      assert {:cancel, _} = AvailabilityScope.perform(%Oban.Job{args: bad})
    end

    for n <- [-1, 366] do
      assert :invalid_range = AvailabilityBuild.plan(s.day, s.day, Date.add(s.day, n))
    end

    first = ~D[2028-02-29]

    for n <- [1, 7, 8] do
      assert {:ok, last} = AvailabilityBuild.plan(first, first, Date.add(first, n - 1))
      assert Date.diff(last, first) == min(7, n) - 1
    end
  end

  test "a repeated delivery after lease expiry wins at the same revision" do
    s = studio()
    p = performer(s)
    org = s.org.id
    b = s.branch.id
    {:ok, _} = Projection.register_day(org, b, p.id, s.day)

    assert {:ok, 0} =
             AvailabilityScope.rebuild(
               org,
               b,
               fn
                 :calculated ->
                   assert :ok =
                            AvailabilityRecovery.perform(%Oban.Job{
                              args: %{"version" => 2, "after" => 0}
                            })

                   assert {:ok, 1} = AvailabilityScope.rebuild(org, b)
                   :ok

                 _ ->
                   :ok
               end,
               0
             )

    assert {:ok, nil} = AvailabilityRecovery.recover(org)
  end

  test "changed parent during calculation keeps the day pending without waiting for expiry" do
    s = studio()
    p = performer(s)
    org = s.org.id
    b = s.branch.id
    {:ok, _} = Projection.register_day(org, b, p.id, s.day)

    for person <- [nil, p.id] do
      assert {:ok, :stale} =
               AvailabilityScope.rebuild(org, b, fn
                 :calculated -> AvailabilityScope.change(org, b, person)
                 _ -> :ok
               end)

      row = Repo.get_by!(AvailabilityBuild, organization_id: org)
      assert row.pending_since
      refute row.built_at
      refute row.claim
    end

    assert {:ok, 1} = AvailabilityScope.rebuild(org, b)
  end

  test "switch to studio while calculating fences the shared row" do
    s = studio()
    p = performer(s)
    {:ok, _} = Projection.register_day(s.org.id, s.branch.id, p.id, s.day)

    assert {:ok, :stale} =
             AvailabilityScope.rebuild(s.org.id, s.branch.id, fn
               :calculated ->
                 assert {:ok, _} = Ritmica.OrganizationSchemaFixture.create_current(s.org.id)
                 :ok

               _ ->
                 :ok
             end)

    assert is_nil(Repo.get_by!(AvailabilityBuild, organization_id: s.org.id).built_at)
  end

  test "revisiting Monday and Friday after Tuesday preserves age and the rest of the page" do
    s = studio()
    p = performer(s)
    org = s.org.id
    b = s.branch.id
    monday = Date.add(Date.utc_today(), 1 - Date.day_of_week(Date.utc_today()))
    days = Enum.map(0..7, &Date.add(monday, &1))

    for day <- days do
      {:ok, _} = Projection.register_day(org, b, p.id, day)
    end

    query = from(d in AvailabilityBuild, where: d.organization_id == ^org, order_by: d.day)

    scope =
      from(a in AvailabilityScope,
        where: a.organization_id == ^org and a.branch_id == ^b and is_nil(a.performer_id)
      )

    change = fn ->
      AvailabilityScope.change(org, b, nil)

      Repo.update_all(scope,
        set: [first_day: monday, next_day: monday, last_day: List.last(days)]
      )
    end

    for _ <- days, do: assert({:ok, 1} = AvailabilityScope.rebuild(org, b))
    change.()
    age = Repo.one!(scope).pending_since
    assert {:ok, 1} = AvailabilityScope.rebuild(org, b)
    assert {:ok, 1} = AvailabilityScope.rebuild(org, b)
    assert Enum.at(Repo.all(query), 1).pending_since == nil
    for _ <- 1..20, do: change.()
    assert Repo.one!(scope).next_day == monday
    assert Repo.one!(scope).pending_since == age
    for _ <- 1..12, do: AvailabilityScope.rebuild(org, b)
    target = Repo.one!(scope)
    assert is_nil(target.pending_since)

    assert Enum.all?(
             Repo.all(query),
             &(&1.branch_revision == target.revision and is_nil(&1.pending_since))
           )
  end

  test "eight people on one date require two claims and cleanup skips outstanding rows" do
    s = studio()
    org = s.org.id
    b = s.branch.id

    for i <- 1..8 do
      p = performer(s, "Trainer #{i}")
      {:ok, _} = Projection.register_day(org, b, p.id, ~D[2024-02-29])
    end

    assert {:ok, 7} = AvailabilityScope.rebuild(org, b)
    assert {:ok, 7} = AvailabilityRecovery.prune(org)
    assert {:ok, 1} = AvailabilityScope.rebuild(org, b)
    assert {:ok, 1} = AvailabilityRecovery.prune(org)
  end

  for layout <- [:public, :studio] do
    @layout layout
    test "#{layout} publishes a week and a distant day and fences deletion and recreation" do
      s = if @layout == :public, do: studio(), else: provisioned_studio("rebuild-studio")
      p = performer(s)
      org = s.org.id
      b = s.branch.id
      opts = [prefix: Ecto.get_meta(s.branch, :prefix)]
      date = Date.add(s.day, 99)
      fetch = fn -> Repo.get_by!(AvailabilityBuild, [organization_id: org, day: date], opts) end
      register = fn -> Projection.register_day(org, b, p.id, date) end
      {:ok, _} = register.()
      old = fetch.()

      assert {:ok, 0} =
               AvailabilityScope.rebuild(org, b, fn
                 :calculated ->
                   Repo.delete!(old)
                   {:ok, _} = register.()
                   :ok

                 _ ->
                   :ok
               end)

      refute fetch.().generation == old.generation
      assert is_nil(fetch.().built_at)
      assert :ok = AvailabilityRecovery.warm(org, b, p.id)
      for _ <- 1..8, do: assert({:ok, 1} = AvailabilityScope.rebuild(org, b))
      assert {:ok, nil} = AvailabilityRecovery.recover(org)
      assert fetch.().format_version == 2
      assert fetch.().free == []
    end
  end
end

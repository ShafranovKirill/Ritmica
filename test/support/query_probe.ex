defmodule Ritmica.QueryProbe do
  @moduledoc """
  Synchronous Ecto observations for serial tests. Only counters and plan shapes leave memory.
  Use a pid for a single connection's caller or :all for a LiveView including mount.
  """
  alias Ritmica.Repo

  def capture(fun, caller \\ :all) do
    table = :ets.new(:probe, [:ordered_set, :public])

    :ok =
      :telemetry.attach(table, [:ritmica, :repo, :query], &__MODULE__.event/4, {table, caller})

    try do
      {us, result} = :timer.tc(fun)
      {result, us / 1000, Enum.map(:ets.tab2list(table), &elem(&1, 1))}
    after
      :telemetry.detach(table)
      :ets.delete(table)
    end
  end

  def event(_, times, meta, {table, caller}) when caller == :all or caller == self() do
    rows =
      case meta.result do
        {:ok, %{rows: rows}} when is_list(rows) -> length(rows)
        _ -> 0
      end

    query = %{
      sql: meta.query,
      params: meta.params,
      rows: rows,
      db: ms(times, :query_time),
      pool: ms(times, :queue_time)
    }

    :ets.insert(table, {System.unique_integer([:monotonic]), query})
  end

  def event(_, _, _, _), do: :ok

  defp ms(times, key),
    do: System.convert_time_unit(Map.get(times, key, 0), :native, :nanosecond) / 1_000_000

  def source(%{sql: sql}) do
    case Regex.run(~r/(?:FROM|UPDATE|INTO) (?:"\w+"\.)?"(\w+)"/i, sql) do
      [_, name] -> name
      _ -> "other"
    end
  end

  defp purpose(q) do
    cond do
      q.sql =~ ~r/^(begin|commit|rollback|savepoint|release)/i ->
        :tx

      q.sql =~ ~r/^(INSERT|DELETE|UPDATE)/i ->
        :write

      source(q) in ~w(accounts memberships membership_branches organizations organization_routes workplace_sessions workplace_credentials branches) ->
        :scope

      source(q) == "oban_jobs" ->
        :jobs

      true ->
        :read
    end
  end

  def measure(name, fun, caller \\ :all) do
    {result, time, qs} = capture(fun, caller)
    record(name, time, qs)
    result
  end

  def record(name, time, qs, wait \\ 0) do
    sample = %{
      time: time,
      wait: wait,
      sql: length(qs),
      rows: Enum.sum_by(qs, & &1.rows),
      db: Enum.sum_by(qs, & &1.db),
      pool: Enum.sum_by(qs, & &1.pool),
      locks: Enum.count(qs, &(&1.sql =~ ~r/FOR (NO KEY )?UPDATE/i)),
      profile: Enum.frequencies_by(qs, fn q -> "#{purpose(q)}/#{source(q)}" end)
    }

    Process.put(:samples, Map.update(Process.get(:samples, %{}), name, [sample], &[sample | &1]))
  end

  def save(label, fixture_ms) do
    samples = Process.delete(:samples)

    if path = System.get_env("RITMICA_BENCH") do
      File.mkdir_p!(path)

      data =
        Map.new(samples, fn {name, series} ->
          rows = Enum.reverse(series) |> Enum.drop(2)

          metrics =
            Map.new(~w(time wait sql rows db pool locks)a, fn key ->
              sorted = Enum.sort(Enum.map(rows, & &1[key]))

              values =
                for p <- [0.5, 0.95],
                    do: Float.round(Enum.at(sorted, ceil(length(rows) * p) - 1) * 1.0, 4)

              {key, values}
            end)

          profiles =
            Enum.frequencies_by(rows, & &1.profile)
            |> Enum.map(fn {profile, n} -> %{profile: profile, n: n} end)

          {name, Map.put(metrics, :profiles, profiles)}
        end)

      File.write!(
        Path.join(path, "#{label}.json"),
        Jason.encode!(%{fixture_ms: fixture_ms, actions: data}, pretty: true) <> "\n"
      )
    end
  end

  def plans(name, qs) do
    if path = System.get_env("RITMICA_BENCH") do
      File.mkdir_p!(path)

      plans =
        qs
        |> Enum.filter(&(&1.sql =~ ~r/^SELECT/i and not (&1.sql =~ " FOR ")))
        |> Enum.sort_by(& &1.db, :desc)
        |> Enum.uniq_by(&source/1)
        |> Enum.take(3)
        |> Enum.map(fn q ->
          %{rows: [[[%{"Plan" => root}]]]} =
            Repo.query!("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " <> q.sql, q.params)

          shape(root)
        end)

      File.write!(
        Path.join(path, "plans-#{name}.json"),
        Jason.encode!(plans, pretty: true) <> "\n"
      )
    end
  end

  defp shape(node) do
    node
    |> Map.take([
      "Node Type",
      "Relation Name",
      "Index Name",
      "Actual Rows",
      "Actual Loops",
      "Actual Total Time",
      "Rows Removed by Filter",
      "Shared Hit Blocks",
      "Shared Read Blocks"
    ])
    |> Map.put("Plans", Enum.map(node["Plans"] || [], &shape/1))
  end
end

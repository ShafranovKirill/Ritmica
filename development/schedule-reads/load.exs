defmodule ScheduleLoad do
  import Phoenix.ConnTest
  import Ritmica.ReadProfile
  import Ritmica.SchedulingFixtures
  alias Ritmica.{ActionProbe, Bookings, Repo}
  @endpoint RitmicaWeb.Endpoint

  defp steps do
    if System.get_env("LONG_LOW_RATE") == "1",
      do: [{10, 90}],
      else: [{10, 10}, {50, 15}, {100, 30}]
  end

  def run([node, dir]) do
    true = Mix.env() == :test
    config = Application.fetch_env!(:ritmica, Repo)
    "127.0.0.1" = config[:hostname]
    "ritmica_test" = config[:database]
    true = config[:port] > 1024 and config[:port] != 5432

    Application.put_env(
      :ritmica,
      Repo,
      Keyword.merge(config, pool: DBConnection.ConnectionPool, pool_size: 6)
    )

    Mix.Task.run("app.start")
    if node == "2", do: await_file(Path.join(dir, "seed"), 600)
    s = managed(:pro, "bench-#{node}")
    if node == "1", do: File.touch!(Path.join(dir, "seed"))
    publish(s)
    people = for i <- 1..12, do: populate(s, i..i).person
    one = hd(people)

    days =
      for offset <- 1..16 do
        day = Date.add(s.day, offset)
        for p <- people, do: shift(s, p, %{day: day, weekday: nil})
        %{s | day: day}
      end

    :ok = :telemetry.attach(__MODULE__, [:ritmica, :action], &__MODULE__.record/4, nil)
    hot = fn -> read(s, %{performer_id: "any"}) end

    if System.get_env("ROLLOUT") in ["shadow", "pilot", "direct"] do
      alias Ritmica.Scheduling.{AvailabilityScope, Projection}

      mode =
        %{"shadow" => :shadow, "pilot" => :pilot, "direct" => :direct}[
          System.fetch_env!("ROLLOUT")
        ]

      Application.put_env(:ritmica, :availability_rollout, %{s.org.id => %{day: mode}})
      :telemetry.attach(:rollout, [:ritmica, :scheduling, :rollout], &__MODULE__.observe/4, nil)

      for {label, batch} <- [empty: [], partial: [one], ready: tl(people)] do
        for p <- batch, offset <- -1..1 do
          {:ok, _} = Projection.register_day(s.org.id, s.branch.id, p.id, Date.add(s.day, offset))
        end

        for _ <- 1..(length(batch) * 3)//1, do: AvailabilityScope.rebuild(s.org.id, s.branch.id)
        hot.()
        times = for _ <- 1..30, do: elem(:timer.tc(hot), 0)
        IO.inspect({node, label, Process.get(:comparison), Enum.at(Enum.sort(times), 28)})
      end
    end

    for _ <- 1..5, do: hot.()

    overhead =
      for round <- 1..6,
          enabled <- if(rem(round, 2) == 0, do: [true, false], else: [false, true]) do
        if enabled, do: ActionProbe.attach()
        series = for _ <- 1..10, do: measure(0, if(enabled, do: :on, else: :off), hot)
        if enabled, do: :telemetry.detach(ActionProbe)
        series
      end

    :ok = ActionProbe.attach()
    cold = for d <- days, do: measure(0, :cold, fn -> read(d, %{}) end)
    File.touch!(Path.join(dir, node))
    start = barrier(dir)

    {steps, _, _} =
      Enum.reduce(steps(), {[], start, 0}, fn {rate, seconds}, {acc, at, written} ->
        count = div(rate * seconds, 2)

        results =
          1..count
          |> Task.async_stream(
            fn i ->
              target = at + div((i - 1) * 2000, rate)
              Process.sleep(max(0, target - System.system_time(:millisecond)))

              cond do
                rem(i, 40) == 0 ->
                  n = written + div(i, 40) - 1
                  p = Enum.at(people, rem(n, 12))
                  time = Time.add(~T[11:15:00], div(n, 12) * 3600)

                  measure(
                    rate,
                    :write,
                    fn ->
                      ActionProbe.span(:command, fn ->
                        {:ok, [_]} =
                          Bookings.book(s.owner.id, s.org.id, "load-#{n}", s.customer.id, [
                            selection(s, moment(s, time), p)
                          ])
                      end)
                    end,
                    target
                  )

                rem(i, 4) == 0 ->
                  measure(rate, :one, fn -> read(s, %{performer_id: one.id}) end, target)

                true ->
                  measure(rate, :all, hot, target)
              end
            end,
            max_concurrency: 40,
            timeout: 30000
          )
          |> Enum.map(fn {:ok, row} -> row end)

        {[results | acc], at + seconds * 1000, written + div(count, 40)}
      end)

    if System.get_env("ROLLOUT") in ["shadow", "pilot", "direct"] do
      {:ok, oldest} = Ritmica.Scheduling.AvailabilityRecovery.recover(s.org.id)

      {:ok, pending} =
        Ritmica.OrganizationStorage.run(s.org.id, fn ->
          {:ok, Repo.aggregate(Ritmica.Scheduling.AvailabilityBuild.pending(s.org.id), :count)}
        end)

      IO.inspect(
        {node, :pending, pending,
         oldest && DateTime.diff(DateTime.utc_now(), oldest, :millisecond)}
      )

      Application.delete_env(:ritmica, :availability_rollout)
      Process.delete(:comparison)
      hot.()
      nil = Process.get(:comparison)
      IO.inspect({node, :direct})
    end

    File.write!(
      Path.join(dir, node <> ".json"),
      Jason.encode!(List.flatten([overhead, cold, steps]))
    )
  end

  defp await_file(_, 0), do: raise("seed timeout")

  defp await_file(file, n) do
    unless File.exists?(file) do
      Process.sleep(100)
      await_file(file, n - 1)
    end
  end

  defp barrier(dir) do
    if File.exists?(Path.join(dir, "1")) and File.exists?(Path.join(dir, "2")) do
      file = Path.join(dir, "start")
      File.write(file, to_string(System.system_time(:millisecond) + 1000), [:exclusive])

      case File.read!(file) do
        "" -> barrier(dir)
        stamp -> String.to_integer(stamp)
      end
    else
      Process.sleep(100)
      barrier(dir)
    end
  end

  def observe(_, counts, meta, _) do
    if meta.outcome in [:unstable, :mismatch], do: IO.inspect(meta)
    Process.put(:comparison, {meta.outcome, counts.hits, counts.misses})
  end

  def record(_, values, _, _), do: Process.put(:metrics, values)

  defp read(s, filter) do
    %{status: 200, resp_body: body} = get(build_conn(), path(s, filter))
    true = byte_size(body) > 100
  end

  defp measure(rate, kind, fun, target \\ nil) do
    Process.delete(:metrics)
    start = System.system_time(:millisecond)

    {us, ok} =
      :timer.tc(fn ->
        try do
          fun.()
          true
        rescue
          e ->
            IO.inspect({kind, e.__struct__})
            false
        end
      end)

    m = Process.delete(:metrics) || %{}

    %{
      rate: rate,
      kind: kind,
      ok: ok,
      ms: us / 1000,
      lag: start - (target || start),
      sql: m[:sql] || 0,
      db: (m[:db] || 0) / 1_000_000,
      pool: (m[:pool] || 0) / 1_000_000,
      bytes: m[:bytes] || 0
    }
  end
end

ScheduleLoad.run(System.argv())

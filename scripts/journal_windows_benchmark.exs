unless Mix.env() == :test, do: raise("requires MIX_ENV=test and the test sandbox")

defmodule JournalMeasurement do
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Repo, Scheduling}
  alias Ritmica.Scheduling.{Journal, BookingWeek, Projection}

  def query(_, _measurement, metadata, _) do
    if Process.get(:sample) do
      {n, locked} = Process.get(:sample)
      sql = metadata.query || ""

      locked =
        locked ||
          if Regex.match?(~r/FOR (?:NO KEY UPDATE|UPDATE|SHARE)|pg_advisory_xact_lock/i, sql),
            do: System.monotonic_time(:microsecond)

      Process.put(:sample, {n + 1, locked})
    end
  end

  def run do
    Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    s = studio("window-benchmark")
    public!(s)

    people =
      for i <- 1..4 do
        p = performer(s, "Person #{i}")

        for weekday <- 1..7,
            do:
              rule(s, p, %{
                weekday: weekday,
                kind: :shift,
                starts_at: ~T[08:00:00],
                ends_at: ~T[22:00:00]
              })

        p
      end

    trainer = hd(people)

    specs =
      for d <- 0..12,
          h <- 9..16,
          do: %{
            starts_at: moment(s, Time.new!(h, 0, 0), Date.add(s.day, d)),
            performer_id: trainer.id,
            capacity: 4
          }

    :telemetry.attach(:journal_measure, [:ritmica, :repo, :query], &__MODULE__.query/4, nil)

    results =
      for {label, before, read} <- [
            {"journal_day", fn -> :ok end,
             fn -> Journal.free_windows(s.owner.id, s.org.id, s.branch.id, s.day, 1, %{}) end},
            {"journal_week", fn -> :ok end,
             fn ->
               Journal.free_windows(s.owner.id, s.org.id, s.branch.id, s.day, 7, %{
                 performer_id: trainer.id
               })
             end},
            {"public_cold", fn -> Repo.delete_all(Projection) end,
             fn ->
               BookingWeek.read(s.org.id, s.branch.id, s.service.id, :any, s.day, s.day, nil)
             end},
            {"public_hot", fn -> :ok end,
             fn ->
               BookingWeek.read(s.org.id, s.branch.id, s.service.id, :any, s.day, s.day, nil)
             end},
            {"groups_104", fn -> :ok end,
             fn ->
               Repo.transaction(fn ->
                 {:ok, %{sessions: sessions}} =
                   Scheduling.create_series(s.owner.id, s.org.id, s.branch.id, s.service.id, %{
                     name: "104",
                     sessions: specs
                   })

                 Repo.rollback(Enum.map(sessions, & &1.id))
               end)
             end}
          ],
          into: %{} do
        samples =
          for _ <- 1..20 do
            before.()
            Process.put(:sample, {0, nil})
            t0 = System.monotonic_time(:microsecond)
            {status, result} = read.()

            if (label == "groups_104" and
                  (status != :error or not is_list(result) or length(result) != 104)) or
                 (label != "groups_104" and status != :ok),
               do: raise("failed #{label}")

            t1 = System.monotonic_time(:microsecond)
            {n, locked} = Process.delete(:sample)
            {t1 - t0, n, :erlang.external_size(result), if(locked, do: t1 - locked, else: 0)}
          end

        metrics =
          for {name, i} <- Enum.with_index(~w(p95_us queries response_term_bytes locked_us)),
              into: %{},
              do: {name, Enum.sort(Enum.map(samples, &elem(&1, i))) |> Enum.at(18)}

        {label, metrics}
      end

    IO.puts(Jason.encode!(results))
    Ecto.Adapters.SQL.Sandbox.checkin(Repo)
  end
end

if System.get_env("BENCH_BASELINE") == "1" do
  Code.compiler_options(ignore_module_conflict: true)

  for path <-
        ~w(lib/ritmica/audit.ex lib/ritmica/scheduling/projection.ex lib/ritmica/scheduling/calendar.ex lib/ritmica/scheduling/booking_week.ex lib/ritmica/scheduling.ex) do
    {source, 0} = System.cmd("git", ["show", "77c6803:" <> path])
    Code.compile_string(source, path)
  end
end

JournalMeasurement.run()

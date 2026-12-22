defmodule Ritmica.NightlyProfileTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  import Ecto.Query
  alias Ritmica.{Bookings, Organizations, Payments}
  alias Ritmica.Scheduling.Booking
  alias Ritmica.Reports.Nightly

  for years <- [1, 5] do
    test "#{years} years" do
      years = unquote(years)
      s = studio("profile-#{years}")

      {:ok, _} =
        Organizations.set_blocks(s.operator.id, s.org.id, [:payments, :reports_and_payroll])

      p = performer(s)
      for weekday <- 1..7, do: shift(s, p, %{weekday: weekday})

      {:ok, [a, b, c]} =
        Bookings.book(
          s.owner.id,
          s.org.id,
          "sample",
          s.customer.id,
          for(h <- [~T[10:00:00], ~T[12:00:00], ~T[14:00:00]], do: selection(s, moment(s, h), p))
        )

      {:ok, _} = Payments.charge(s.owner.id, s.org.id, "cash", [c], :cash)
      at = Nightly.cutoff(DateTime.utc_now())
      first = Date.add(DateTime.to_date(at), -365 * years)
      template = Repo.get!(Booking, a) |> Map.take(Booking.__schema__(:fields) -- [:id])

      Repo.insert_all(
        Booking,
        for i <- 0..(365 * years - 1)//7 do
          x = attrs(s, Date.add(first, i))

          {:ok, o} =
            Ritmica.Scheduling.Occupancy.reserve(s.branch, p.id, {x.starts_at, x.ends_at})

          Map.merge(%{template | occupancy_id: o.id}, x)
        end
      )

      for {id, i} <- [{a, 19}, {b, 20}, {c, 21}], do: edit(id, attrs(s, Date.add(first, i)))
      measure(s, at, years, :initial, first)

      for {task, i} <-
            Enum.with_index([:replay, :unchanged, :day, :cancel, :correct, :move, :refund]) do
        case task do
          :day -> edit(a, attrs(s, Date.add(DateTime.to_date(at), 1)))
          :cancel -> edit(a, %{status: :cancelled})
          :correct -> edit(b, %{attendance: :waiting})
          :move -> edit(b, attrs(s, Date.add(first, 55)))
          :refund -> {:ok, _} = Bookings.cancel(s.owner.id, s.org.id, "refund", c, "studio")
          _ -> :ok
        end

        measure(s, DateTime.add(at, i, :day), years, task, first)
      end
    end
  end

  defp attrs(s, d) do
    t = moment(s, ~T[10:00:00], d)
    %{starts_at: t, ends_at: DateTime.add(t, 30, :minute), attendance: :arrived}
  end

  defp edit(id, attrs),
    do: Repo.get!(Booking, id) |> Ecto.Changeset.change(attrs) |> Repo.update!()

  defp wal,
    do:
      Repo.query!("SELECT pg_wal_lsn_diff(pg_current_wal_insert_lsn(),'0/0')::bigint").rows
      |> hd()
      |> hd()

  defp measure(s, at, years, task, first) do
    job = %Oban.Job{
      args: %{"org" => s.org.id, "branch" => s.branch.id, "cutoff" => DateTime.to_iso8601(at)}
    }

    :erlang.garbage_collect()
    :telemetry.attach(__MODULE__, [:ritmica, :repo, :query], &__MODULE__.observe/4, self())
    before = wal()
    Process.put(:metrics, {0, 0, 0, 0})
    start = System.monotonic_time(:microsecond)

    try do
      :ok = Nightly.perform(job)
      stop = System.monotonic_time(:microsecond)
      {daily, rates, mem, n} = Process.get(:metrics)
      bytes = wal() - before
      count = Repo.aggregate(from(f in Nightly.base(s.branch), where: f.kind == "daily"), :count)

      assert count ==
               Date.diff(
                 DateTime.to_date(at),
                 first
               )

      if task == :replay,
        do: assert(n == 0),
        else: assert(start <= daily and daily <= rates and rates <= stop)

      phases = if daily != 0, do: [daily - start, rates - daily, stop - rates], else: []
      IO.inspect({years, task, stop - start, phases, mem, n, bytes}, charlists: :as_lists)
    after
      :telemetry.detach(__MODULE__)
    end
  end

  def observe(_, times, meta, pid) when pid == self() do
    {daily, rates, mem, n} = Process.get(:metrics, {0, 0, 0, 0})
    t = System.monotonic_time(:microsecond)
    daily = if meta.query =~ "INSERT INTO" and "daily" in meta.params, do: t, else: daily

    rates =
      if meta.query =~ "->'paid'",
        do: t - System.convert_time_unit(times.total_time, :native, :microsecond),
        else: rates

    n =
      case meta.result do
        {:ok, %{command: :insert, num_rows: rows}} -> n + rows
        _ -> n
      end

    Process.put(:metrics, {daily, rates, max(mem, elem(Process.info(self(), :memory), 1)), n})
  end

  def observe(_, _, _, _), do: :ok
end

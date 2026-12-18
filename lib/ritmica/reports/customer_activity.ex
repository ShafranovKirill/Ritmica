defmodule Ritmica.Reports.CustomerActivity do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Repo, Reports}
  alias Ritmica.Customers.Customer
  alias Ritmica.Reports.{CardQuery, VisitCohorts}
  alias Ritmica.LocalTime, as: Calendar

  def read(branches, days, 31, filters) do
    zones = Map.new(branches, &{&1.id, &1.time_zone})
    now = DateTime.utc_now()
    limit = DateTime.new!(Date.add(days.last, 92), ~T[00:00:00], "Etc/UTC")

    visits =
      VisitCohorts.history(Map.keys(zones), Enum.min([now, limit], DateTime))
      |> Enum.group_by(& &1.customer)

    rows =
      for {_, history} <- visits,
          {v, next} <- Enum.zip(history, tl(history) ++ [nil]),
          local = DateTime.shift_zone!(v.at, zones[v.branch_id]),
          date = DateTime.to_date(local),
          date in days,
          VisitCohorts.match_filter?(v, local, filters),
          Date.diff(Calendar.local_date(now, %{time_zone: zones[v.branch_id]}), date) > 90,
          gap =
            if(next,
              do: Date.diff(Calendar.local_date(next.at, %{time_zone: zones[v.branch_id]}), date),
              else: nil
            ),
          threshold <- [7, 14, 30, 60],
          is_nil(gap) or gap > threshold do
        Map.put(
          CardQuery.row(
            v.id,
            v.at,
            "after_#{threshold}d_by_90d",
            "customers",
            if(gap && gap <= 90, do: 1, else: 0),
            1
          ),
          :branch_id,
          v.branch_id
        )
        |> Map.put(:customer_id, v.customer)
      end

    rows = rows |> Enum.sort_by(&{&1.at, &1.id}) |> Enum.uniq_by(&{&1.customer_id, &1.series})

    totals =
      for t <- CardQuery.totals(rows),
          do:
            Map.merge(t, %{
              sample_size: t.denominator,
              comparison_note: if(t.denominator < 15, do: "Мало данных для сравнения")
            })

    %{
      rows: rows,
      totals: totals,
      state:
        cond do
          totals != [] and Enum.all?(totals, &(&1.denominator < 15)) -> :small_sample
          totals != [] -> :available
          true -> :no_history
        end
    }
  end

  def read(branches, days, n, f) do
    zones = Map.new(branches, &{&1.id, &1.time_zone})
    cutoff = DateTime.new!(Date.add(days.last, 2), ~T[00:00:00], "Etc/UTC")
    now = DateTime.utc_now()
    finish = if DateTime.before?(cutoff, now), do: cutoff, else: now

    visits =
      VisitCohorts.history(Map.keys(zones), finish)
      |> Enum.filter(fn v ->
        Date.compare(Calendar.local_date(v.at, %{time_zone: zones[v.branch_id]}), days.last) !=
          :gt
      end)

    clients = Enum.group_by(visits, & &1.customer)

    rows =
      case n do
        19 -> registration(branches, days, clients)
        32 -> gaps(clients, days, zones, f)
        36 -> former_instructors(clients, visits, days, zones, f)
      end

    totals = CardQuery.totals(rows)
    %{rows: rows, totals: totals, state: if(rows == [], do: :no_history, else: :available)}
  end

  defp former_instructors(clients, visits, days, zones, f) do
    # Use the last actual class in the selected locations as the reference point.
    last_classes =
      visits
      |> Enum.group_by(& &1.performer)
      |> Map.new(fn {p, rows} -> {p, Enum.max_by(rows, & &1.at, DateTime).at} end)

    for {_, history} <- clients,
        {p, seen} <- Enum.group_by(history, & &1.performer),
        p != nil and length(seen) >= 2,
        last = List.last(seen),
        departure = last_classes[p],
        date = Calendar.local_date(departure, %{time_zone: zones[last.branch_id]}),
        Date.add(date, 60) in days and Date.diff(Date.utc_today(), date) >= 60,
        VisitCohorts.match_filter?(last, DateTime.shift_zone!(last.at, zones[last.branch_id]), f) do
      returned = Enum.any?(history, &(&1.performer != p and DateTime.after?(&1.at, departure)))

      Map.put(
        CardQuery.row(
          last.id,
          departure,
          "performer_#{p}_returned",
          "customers",
          if(returned, do: 1, else: 0),
          1
        ),
        :branch_id,
        last.branch_id
      )
    end
  end

  defp registration(branches, days, clients) do
    rows =
      for b <- branches,
          {l, r} = Reports.bounds(days, b),
          {id, at} <-
            Repo.all(
              from(c in Customer,
                where:
                  c.organization_id == ^b.organization_id and c.branch_id == ^b.id and
                    c.inserted_at >= ^l and c.inserted_at < ^r,
                select: {c.person_id, c.inserted_at}
              )
            ),
          visits = Map.get(clients, id, []) |> Enum.reject(&DateTime.before?(&1.at, at)),
          step <- [0, 1, 2, 5],
          do:
            Map.put(
              CardQuery.row(
                id,
                at,
                "visit_#{step}",
                "customers",
                if(length(visits) >= step, do: 1, else: 0),
                1
              ),
              :branch_id,
              b.id
            )

    rows |> Enum.sort_by(& &1.at) |> Enum.uniq_by(&{&1.id, &1.series})
  end

  defp gaps(clients, days, zones, f) do
    for {_, visits} <- clients,
        [previous, next] <- Enum.chunk_every(visits, 2, 1, :discard),
        local = DateTime.shift_zone!(next.at, zones[next.branch_id]),
        date = DateTime.to_date(local),
        date in days,
        VisitCohorts.match_filter?(next, local, f),
        gap =
          Date.diff(
            date,
            Calendar.local_date(previous.at, %{time_zone: zones[previous.branch_id]})
          ),
        gap >= 14 do
      payment =
        cond do
          next.admission -> "free_admission"
          next.pass_status in [:reserved, :spent] -> "pass"
          true -> "single"
        end

      series =
        "#{payment}/#{if next.discount, do: "discount", else: "full_price"}/#{if previous.performer == next.performer, do: "same", else: "different"}"

      Map.put(CardQuery.row(next.id, next.at, series, "returns", 1), :branch_id, next.branch_id)
    end
  end
end

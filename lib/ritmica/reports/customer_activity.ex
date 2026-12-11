defmodule Ritmica.Reports.CustomerActivity do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Repo, Reports}
  alias Ritmica.Customers.Customer
  alias Ritmica.Reports.{CardQuery, VisitCohorts}
  alias Ritmica.Scheduling.Calendar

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
        31 -> gaps(clients, days, zones, f, false)
        32 -> gaps(clients, days, zones, f, true)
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
    for b <- branches,
        {l, r} = Reports.bounds(days, b),
        {id, at} <-
          Repo.all(
            from(c in Customer,
              where:
                c.organization_id == ^b.organization_id and c.branch_id == ^b.id and
                  c.inserted_at >= ^l and c.inserted_at < ^r,
              select: {c.id, c.inserted_at}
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
  end

  defp gaps(clients, days, zones, f, details?) do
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
        gap > 0 and (not details? or gap >= 14) do
      series =
        if details? do
          payment =
            cond do
              next.admission -> "free_admission"
              next.pass_status in [:reserved, :spent] -> "pass"
              true -> "single"
            end

          "#{payment}/#{if next.discount, do: "discount", else: "full_price"}/#{if previous.performer == next.performer, do: "same", else: "different"}"
        else
          "gap_#{gap}d"
        end

      Map.put(CardQuery.row(next.id, next.at, series, "returns", 1), :branch_id, next.branch_id)
    end
  end
end

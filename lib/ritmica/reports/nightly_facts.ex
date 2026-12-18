defmodule Ritmica.Reports.NightlyFacts do
  @moduledoc false

  alias Ritmica.Reports.{CardRows, Nightly}
  alias Ritmica.LocalTime, as: Calendar
  alias Ritmica.Scheduling.ReportFacts

  def read([b] = branches, days, 30, filters, now) do
    as_of = Enum.min([days.last, Calendar.local_date(now, b)], Date)

    with %{"live_from" => live_from} <- Nightly.boundary(b),
         first_live = Date.from_iso8601!(live_from),
         true <- Date.compare(as_of, first_live) != :gt do
      rows = Nightly.contact_rows(b, as_of, first_live, now)

      contacts_result(rows, rows != [] or contact_history?([b], as_of))
    else
      _ -> combined(branches, days, 30, filters, now)
    end
  end

  def read(branches, days, n, filters, now), do: combined(branches, days, n, filters, now)

  defp contact_history?(branches, last) do
    Enum.any?(branches, fn b ->
      {_, right} = Calendar.bounds(last, b)

      ReportFacts.attended_before?(b, right)
    end)
  end

  defp contacts_result([], true),
    do: %{
      rows: [],
      totals: [%{series: "contact", unit: "customers", value: 0, denominator: nil}],
      state: :available
    }

  defp contacts_result(rows, _),
    do: %{
      rows: rows,
      totals: CardRows.totals(rows),
      state: if(rows == [], do: :no_history, else: :available)
    }

  defp combined(branches, days, n, filters, now) do
    sources =
      for b <- branches do
        case Nightly.boundary(b) do
          nil ->
            Nightly.ensure_queued(b, now)
            {b, :updating, []}

          marker ->
            {status, data} = Nightly.data(b, days.first, days.last, now, marker, n)
            {b, status, data}
        end
      end

    {rows, missing} =
      if n == 30, do: contacts(sources, days.last, now), else: estimates(sources, days, filters)

    state =
      cond do
        Enum.any?(sources, fn {_, s, _} -> s == :updating end) -> :updating
        missing > 0 and rows == [] -> :no_paid_analogues
        rows == [] -> :no_history
        true -> :available
      end

    %{
      rows: rows,
      totals: CardRows.totals(rows),
      state: state,
      unpriced_intervals: missing,
      estimate: n == 63
    }
  end

  defp contacts(sources, last, now) do
    clients =
      for {b, _, data} <- sources,
          {day, facts} <- data,
          client <- facts["visits"] || facts[:visits] || [],
          do: {client, {day, b}}

    rows =
      for {client, history} <- Enum.group_by(clients, &elem(&1, 0), &elem(&1, 1)),
          ordered =
            history
            |> Enum.sort_by(fn {d, b} -> {Date.to_gregorian_days(d), b.id} end),
          length(ordered) >= 3,
          {recent, b} = List.last(ordered),
          as_of = Enum.min([last, Calendar.local_date(now, b)], Date),
          gap = Date.diff(as_of, recent),
          normal = median_gap(ordered),
          gap > normal do
        {at, _} = Calendar.bounds(recent, b)

        CardRows.row(client, at, "contact", "customers", 1)
        |> Map.merge(%{branch_id: b.id, customer_id: client, gap_days: gap, median_days: normal})
      end

    {Enum.sort_by(rows, &{-(&1.gap_days - &1.median_days), &1.customer_id}), 0}
  end

  defp median_gap(ordered) do
    gaps =
      ordered
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [{a, _}, {b, _}] -> Date.diff(b, a) end)
      |> Enum.sort()

    size = length(gaps)
    (Enum.at(gaps, div(size - 1, 2)) + Enum.at(gaps, div(size, 2))) / 2
  end

  defp estimates(sources, days, f) do
    Enum.reduce(sources, {[], 0}, fn {b, _, data}, {rows, missing} ->
      prices =
        for {day, facts} <- data,
            [hour, kind, currency, amount, basis] <- facts["paid"] || [],
            do: {{Date.day_of_week(day), hour, kind}, {currency, amount, basis}}

      prefix =
        for {_, facts} <- data,
            [weekday, h, k, c, a, u] <- facts["rates"] || [],
            do: {{weekday, h, k}, {c, a, u}}

      prices = prefix ++ prices

      rates =
        Enum.group_by(prices, &elem(&1, 0), &elem(&1, 1))
        |> Map.new(fn {k, values} ->
          {k,
           Enum.reduce(values, %{}, fn {cur, a, d}, acc ->
             Map.update(acc, cur, {a, d}, fn {x, y} -> {x + a, y + d} end)
           end)}
        end)

      windows =
        for {day, facts} <- data,
            day in days,
            weekday = Date.day_of_week(day),
            f["day_type"] in [nil, if(weekday <= 5, do: "weekday", else: "weekend")],
            [hour, kind, ts, qty] <- facts["empty"] || [],
            is_nil(f["hours"]) or hour in f["hours"],
            do: {kind, ts, qty, Map.get(rates, {weekday, hour, kind}, %{})}

      Enum.reduce(windows, {rows, missing}, fn {kind, ts, qty, matching}, {acc, count} ->
        added =
          for {cur, {amount, basis}} <- matching,
              do:
                CardRows.row(
                  b.id,
                  DateTime.from_unix!(ts),
                  "estimated_#{kind}",
                  cur,
                  round(qty * amount / basis)
                )
                |> Map.put(:branch_id, b.id)

        {added ++ acc, count + if(added == [] and qty > 0, do: 1, else: 0)}
      end)
    end)
  end
end

defmodule Ritmica.Reports.CardRows do
  @moduledoc "Card observations, grouped totals and local-hour intervals."
  @doc false
  def totals(rows) do
    Enum.reduce(rows, %{}, fn row, acc ->
      key = {row.series, row.unit}

      Map.update(acc, key, {row.value, row.denominator}, fn {v, d} ->
        {v + row.value, if(d, do: d + row.denominator)}
      end)
    end)
    |> Enum.sort()
    |> Enum.map(fn {{series, unit}, {value, denominator}} ->
      %{series: series, unit: unit, value: value, denominator: denominator}
    end)
  end

  @doc false
  def hour_slices(day, b, a, z) do
    boundaries =
      for hour <- 0..23,
          instant <- Ritmica.LocalTime.local_times(day, Time.new!(hour, 0, 0), b),
          do: DateTime.to_unix(instant, :microsecond)

    for [left, right] <-
          [a, z | boundaries]
          |> Enum.filter(&(&1 >= a and &1 <= z))
          |> Enum.uniq()
          |> Enum.sort()
          |> Enum.chunk_every(2, 1, :discard),
        at = DateTime.from_unix!(left, :microsecond),
        do: {DateTime.shift_zone!(at, b.time_zone).hour, at, left, right}
  end

  @doc false
  def row(id, at, series, unit, value, denominator \\ nil),
    do: %{id: id, at: at, series: series, unit: unit, value: value, denominator: denominator}
end

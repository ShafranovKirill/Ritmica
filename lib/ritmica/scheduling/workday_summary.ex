defmodule Ritmica.Scheduling.WorkdaySummary do
  @moduledoc "Combine occupied intervals and daily closures without loading the schedule."
  alias Ritmica.Scheduling.Window

  def actual(facts, intervals, windows, {day_start, day_end}, manual_intervals) do
    left = DateTime.to_unix(day_start, :microsecond)
    right = DateTime.to_unix(day_end, :microsecond)

    closures =
      for %Window{kind: :closed, starts_at: from, ends_at: to} <- windows do
        {max(left, DateTime.to_unix(from, :microsecond)),
         min(right, DateTime.to_unix(to, :microsecond))}
      end

    summarize(facts || [], intervals, closures, manual_intervals)
  end

  def summarize(entries, working, closures, manual_intervals \\ []) do
    booked = entries |> Enum.filter(&(&1.kind == :booked)) |> Enum.sort_by(& &1.interval)
    busy = Enum.map(booked, & &1.interval)
    reserved = for %{kind: :reserved, interval: interval} <- entries, do: interval
    unavailable = for %{kind: :unavailable, interval: interval} <- entries, do: interval
    occupied = merge(busy ++ reserved ++ unavailable ++ closures)
    between = between_activities(booked, manual_intervals)
    free = subtract(merge(working ++ between), occupied)

    %{
      booked: booked,
      occupied_minutes: minutes(merge(busy)),
      free: free,
      free_minutes: minutes(free),
      outside: Enum.any?(busy, &(subtract([&1], working) != [])),
      reserved: merge(reserved),
      blocks: merge(unavailable ++ closures)
    }
  end

  defp between_activities([first, _ | _] = booked, manual) do
    {left, _} = first.interval
    right = booked |> Enum.map(&elem(&1.interval, 1)) |> Enum.max()

    for {from, to} <- manual, a = max(from, left), b = min(to, right), a < b, do: {a, b}
  end

  defp between_activities(_, _), do: []

  def subtract(intervals, cuts) do
    Enum.reduce(cuts, intervals, fn {left, right}, remaining ->
      Enum.flat_map(remaining, fn
        {from, to} when right <= from or left >= to ->
          [{from, to}]

        {from, to} ->
          Enum.filter([{from, min(left, to)}, {max(from, right), to}], fn {a, b} -> a < b end)
      end)
    end)
  end

  defp merge(intervals) do
    intervals
    |> Enum.sort()
    |> Enum.reduce([], fn
      {a, b}, [{from, to} | rest] when a <= to -> [{from, max(to, b)} | rest]
      interval, acc -> [interval | acc]
    end)
    |> Enum.reverse()
  end

  defp minutes(intervals),
    do: div(Enum.sum(for {left, right} <- intervals, do: right - left), 60_000_000)
end

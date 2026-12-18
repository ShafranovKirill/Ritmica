defmodule Ritmica.LocalTime do
  @moduledoc "Local days and UTC instants for a time zone, including DST gaps and overlaps."
  def local_date(datetime, branch),
    do: datetime |> DateTime.shift_zone!(branch.time_zone) |> DateTime.to_date()

  def local_times(day, time, branch) do
    case DateTime.new(day, time, branch.time_zone) do
      {:ok, dt} -> [utc(dt)]
      {:ambiguous, first, second} -> [utc(first), utc(second)]
      {:gap, _, _} -> []
    end
  end

  def bounds(day, branch) do
    {boundary(day, ~T[00:00:00], branch), boundary(Date.add(day, 1), ~T[00:00:00], branch)}
  end

  def boundary(day, time, branch, edge \\ :start) do
    case DateTime.new(day, time, branch.time_zone) do
      {:ok, dt} -> utc(dt)
      {:ambiguous, first, second} -> utc(if edge == :start, do: first, else: second)
      {:gap, _, first_valid} -> utc(first_valid)
    end
  end

  def utc(dt), do: dt |> DateTime.shift_zone!("Etc/UTC") |> DateTime.add(0, :microsecond)
end

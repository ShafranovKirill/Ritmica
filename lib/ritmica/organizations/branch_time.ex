defmodule Ritmica.Organizations.BranchTime do
  @moduledoc "Pure local-time and interval rules shared by spaces and schedules."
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

  def before?(left, right), do: DateTime.compare(left, right) == :lt

  def occupied_span(starts_at, ends_at, terms) do
    {DateTime.add(starts_at, -terms.buffer_before_minutes, :minute),
     DateTime.add(ends_at, terms.buffer_after_minutes, :minute)}
  end

  def fits?(branch, {starts_at, ends_at}, intervals_for_day) do
    last = local_date(DateTime.add(ends_at, -1, :microsecond), branch)

    Enum.all?(Date.range(local_date(starts_at, branch), last), fn day ->
      {left, right} = bounds(day, branch)
      required = {max(us(starts_at), us(left)), min(us(ends_at), us(right))}

      case required do
        {from, to} when from >= to -> true
        {from, to} -> Enum.any?(intervals_for_day.(day), fn {a, b} -> a <= from and b >= to end)
      end
    end)
  end

  def branch_hours(branch, day) do
    case Ritmica.Organizations.Branch.hours_on(branch, day) do
      nil ->
        []

      hours ->
        left = us(boundary(day, Time.from_iso8601!(hours["from"] <> ":00"), branch))
        right = us(boundary(day, Time.from_iso8601!(hours["to"] <> ":00"), branch, :end))
        [{left, right}]
    end
  end

  def boundary(day, time, branch, edge \\ :start) do
    case DateTime.new(day, time, branch.time_zone) do
      {:ok, dt} -> utc(dt)
      {:ambiguous, first, second} -> utc(if edge == :start, do: first, else: second)
      {:gap, _, first_valid} -> utc(first_valid)
    end
  end

  def utc(dt), do: dt |> DateTime.shift_zone!("Etc/UTC") |> DateTime.add(0, :microsecond)
  defp us(dt), do: DateTime.to_unix(dt, :microsecond)
end

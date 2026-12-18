defmodule Ritmica.Organizations.BranchTime do
  @moduledoc "Pure local-time and interval rules shared by spaces and schedules."
  defdelegate local_date(datetime, branch), to: Ritmica.LocalTime
  defdelegate local_times(day, time, branch), to: Ritmica.LocalTime
  defdelegate bounds(day, branch), to: Ritmica.LocalTime
  defdelegate boundary(day, time, branch, edge \\ :start), to: Ritmica.LocalTime
  defdelegate utc(dt), to: Ritmica.LocalTime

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
    case Ritmica.Organizations.LocationDetails.hours_on(branch, day) do
      nil ->
        []

      hours ->
        left = us(boundary(day, Time.from_iso8601!(hours["from"] <> ":00"), branch))
        right = us(boundary(day, Time.from_iso8601!(hours["to"] <> ":00"), branch, :end))
        [{left, right}]
    end
  end

  defp us(dt), do: DateTime.to_unix(dt, :microsecond)
end

defmodule Ritmica.Reports.Summary do
  @moduledoc "Period selection and aggregation for branch and network reports."
  alias Ritmica.Reports.Finance
  alias Ritmica.Scheduling.ReportFacts
  def select_branches(branches, :all), do: {:ok, branches}

  def select_branches(branches, [_ | _] = ids) do
    selected = Enum.filter(branches, &(&1.id in ids))

    if MapSet.new(selected, & &1.id) == MapSet.new(ids),
      do: {:ok, selected},
      else: {:error, :not_found}
  end

  def select_branches(_, _), do: {:error, :branches_required}

  def utilization_by_day(branch, days, left, right) do
    for {day, rows} <- personal_intervals(branch, days, left, right), into: %{} do
      totals =
        Enum.reduce(rows, {0, 0}, fn {_performer, {a, b}, used}, {planned, busy} ->
          {planned + b - a, busy + Enum.sum_by(used, fn {x, y} -> y - x end)}
        end)

      {day, totals}
    end
  end

  defdelegate personal_intervals(branch, days, left, right), to: ReportFacts

  def totals(branches) do
    minutes = Enum.sum_by(branches, & &1.scheduled_minutes)
    occupied = Enum.sum_by(branches, & &1.occupied_minutes)

    revenue =
      for branch <- branches,
          {currency, funds} <- branch.revenue,
          row <- [
            {currency, :charge, funds.charged_minor},
            {currency, :refund, funds.refunded_minor}
          ],
          do: row

    visits = Enum.reduce(branches, %{}, &Map.merge(&2, &1.visits, fn _, a, b -> a + b end))

    %{
      scheduled_minutes: minutes,
      occupied_minutes: occupied,
      utilization: Ritmica.ReportMetrics.ratio(occupied, minutes),
      revenue: Finance.amounts(revenue),
      visits: visits
    }
  end

  def bounds(days, branch) do
    {left, _} = Ritmica.LocalTime.bounds(days.first, branch)
    {_, right} = Ritmica.LocalTime.bounds(days.last, branch)
    {left, right}
  end
end

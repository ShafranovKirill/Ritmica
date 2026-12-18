defmodule Ritmica.Scheduling.WorkdayView do
  @moduledoc "Read models for the work schedule grid and shift editor."
  alias Ritmica.Scheduling.{Calendar, OnlineHours, Rule, WorkdaySummary}

  def cell(branch, day, person_rules, windows, mode, facts, org) do
    {left, right} = Ritmica.Organizations.BranchTime.bounds(day, branch)

    exceptions =
      Enum.filter(
        windows,
        &(DateTime.before?(&1.starts_at, right) and DateTime.after?(&1.ends_at, left))
      )

    intervals = Calendar.working(branch, day, person_rules, exceptions)

    manual_intervals =
      if mode == :actual and Ritmica.WindowAccess.calculated?(org),
        do: Calendar.manual_session_intervals(branch, day, person_rules),
        else: []

    actual =
      actual_cell(
        mode,
        facts,
        intervals,
        exceptions,
        {left, right},
        manual_intervals
      )

    %{
      intervals: intervals,
      minutes: minutes(intervals),
      exceptions: exceptions != [],
      plan: plan_kind(person_rules, day, intervals),
      actual: actual
    }
  end

  defp actual_cell(:plan, _, _, _, _, _), do: nil

  defp actual_cell(:actual, facts, intervals, windows, bounds, manual_intervals),
    do: WorkdaySummary.actual(facts, intervals, windows, bounds, manual_intervals)

  defp plan_kind(rules, day, intervals) do
    effective = Calendar.effective_rules(rules, day)

    cond do
      Enum.any?(effective, &(&1.kind == :closed)) -> :off
      Enum.any?(effective, &(&1.day == day && &1.kind == :shift)) -> :dated
      Enum.any?(effective, &(&1.kind == :shift)) or intervals != [] -> :weekly
      true -> :none
    end
  end

  defp minutes(intervals) do
    Enum.reduce(intervals, 0, fn {from, to}, sum -> sum + div(to - from, 60_000_000) end)
  end

  def editor(branch, day, rules, windows, mode, plan) do
    effective = Calendar.effective_rules(rules, day)
    shifts = intervals(effective, :shift)

    breaks =
      cond do
        mode in [:add, :add_day] -> []
        plan -> effective |> Enum.reject(& &1.class_series_id) |> intervals(:break)
        true -> intervals(effective, :break)
      end

    slots =
      if mode == :online,
        do: OnlineHours.working_minutes(branch, day, rules, windows),
        else: []

    {shifts, breaks, slots}
  end

  def working?(branch, date, rules), do: Calendar.working(branch, date, rules) != []

  def validate_rule(nil, attrs), do: Rule.changeset(%Rule{}, attrs)
  def validate_rule(rule, attrs), do: Rule.changeset(rule, attrs)

  defp intervals(rules, kind) do
    for %{kind: ^kind, starts_at: from, ends_at: to} <- rules,
        do: %{
          "from" => Elixir.Calendar.strftime(from, "%H:%M"),
          "to" => Elixir.Calendar.strftime(to, "%H:%M")
        }
  end
end

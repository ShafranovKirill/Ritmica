defmodule RitmicaWeb.SidebarStaff.PlanPreview do
  @moduledoc false
  alias Ritmica.Scheduling
  alias Ritmica.Organizations.BranchTime, as: Calendar
  alias Ritmica.Scheduling.WorkdayTemplate

  def template_dates(assigns) do
    WorkdayTemplate.dates(assigns.plan, assigns.selected_day, assigns.selected)
  end

  def local_today(branch), do: Calendar.local_date(DateTime.utc_now(), branch)

  def plan_options(plan, mode) when mode in [:remove, :cancel],
    do: %{plan | "pattern" => "manual", "status" => "closed"}

  def plan_options(plan, _), do: plan

  def included_dates(dates, %{plan: %{"pattern" => "manual"}}), do: dates

  def included_dates(dates, assigns),
    do: Enum.reject(dates, &MapSet.member?(assigns.plan_excluded, elem(&1, 0)))

  def single_day_edit?(%{mode: :edit, selected_day: day, person: %{id: pid}} = a, [{day, _}]),
    do: Map.keys(a.plan_rules) == [pid]

  def single_day_edit?(_, _), do: false

  def plan_preview(assigns) do
    case template_dates(assigns) do
      {:ok, dates} ->
        included = included_dates(dates, assigns)
        today = local_today(assigns.branch)

        %{
          valid?: true,
          past?: Enum.any?(included, &Date.before?(elem(&1, 0), today)),
          selected: MapSet.new(included, &elem(&1, 0)),
          working?: Enum.any?(included, &match?({_, :working}, &1)),
          replace?:
            not single_day_edit?(assigns, included) and
              Enum.any?(assigns.plan_rules, fn {_performer, rules} ->
                Enum.any?(included, fn {date, _} ->
                  Scheduling.planned_workday?(assigns.branch, rules, date)
                end)
              end),
          dates: dates
        }

      _ ->
        %{
          valid?: false,
          past?: false,
          selected: MapSet.new(),
          working?: false,
          replace?: false,
          dates: []
        }
    end
  end
end

defmodule Ritmica.Reports do
  @moduledoc "Branch-local visit cohorts, allocated revenue, and scheduled utilization."
  import Ecto.Query

  alias Ritmica.{Access, CRM, Repo}
  alias Ritmica.Reports.Finance
  alias Ritmica.Scheduling.ReportFacts

  def branch(actor, org, id, %Date{} = start, %Date{} = stop) do
    Access.run_in_block(actor, org, :reports, :reports_and_payroll, fn member ->
      with :ok <- CRM.staff_manager(member),
           {:ok, days} <- validate_period(start, stop),
           {:ok, branch} <- ReportFacts.branch(member, id) do
        {:ok, branch_report(branch, days)}
      end
    end)
  end

  def network(actor, org, %Date{} = start, %Date{} = stop, branch_ids \\ :all) do
    Access.run_in_block(actor, org, :network_reports, :reports_and_payroll, fn member ->
      with {:ok, days} <- validate_period(start, stop),
           {:ok, selected} <-
             select_branches(
               ReportFacts.branches(member),
               branch_ids
             ) do
        branches = Enum.map(selected, &branch_report(&1, days))
        {:ok, %{branches: branches, totals: totals(branches)}}
      end
    end)
  end

  def today(actor, org, now \\ DateTime.utc_now()) do
    Ritmica.Reports.Analytics.snapshot(fn ->
      Access.run_in_block(actor, org, :network_reports, :reports_and_payroll, fn member ->
        branches =
          for branch <-
                ReportFacts.branches(member) do
            day = Ritmica.LocalTime.local_date(now, branch)
            {_, midnight} = Ritmica.LocalTime.bounds(day, branch)

            branch_report(branch, Date.range(day, day))
            |> Map.merge(%{day: day, next_visit: next_visit(branch, now, midnight)})
          end

        {:ok, %{branches: branches, totals: totals(branches)}}
      end)
    end)
  end

  defp next_visit(branch, now, midnight) do
    from(b in counted(cohort(branch, now, midnight)),
      where: b.status == :confirmed,
      order_by: [asc: b.starts_at, asc: b.id],
      limit: 1,
      select: %{id: b.id, starts_at: b.starts_at}
    )
    |> Repo.one()
  end

  def select_branches(branches, :all), do: {:ok, branches}

  def select_branches(branches, [_ | _] = ids) do
    selected = Enum.filter(branches, &(&1.id in ids))

    if MapSet.new(selected, & &1.id) == MapSet.new(ids),
      do: {:ok, selected},
      else: {:error, :not_found}
  end

  def select_branches(_, _), do: {:error, :branches_required}

  defdelegate cash_journal(actor, org, start, stop, time_zone), to: Finance

  @doc false
  defdelegate validate_period(start, stop), to: Ritmica.ReportMetrics

  defp branch_report(branch, days) do
    {left, right} = bounds(days, branch)

    cohort = cohort(branch, left, right)

    visits =
      Repo.all(from(b in counted(cohort), group_by: b.status, select: {b.status, count(b.id)}))
      |> Map.new()

    revenue = Finance.revenue(from(b in cohort, select: b.id))
    {minutes, occupied} = utilization(branch, days, left, right)

    %{
      branch_id: branch.id,
      time_zone: branch.time_zone,
      visits: visits,
      revenue: revenue,
      scheduled_minutes: minutes,
      occupied_minutes: occupied,
      utilization: ratio(occupied, minutes)
    }
  end

  defdelegate cohort(branch, left, right), to: ReportFacts

  defdelegate counted(query), to: Ritmica.VisitFacts
  defdelegate attended(query), to: Ritmica.VisitFacts

  defdelegate revenue(booking_ids), to: Finance

  defp utilization(branch, days, left, right) do
    {scheduled, occupied} =
      utilization_by_day(branch, days, left, right)
      |> Map.values()
      |> Enum.reduce({0, 0}, fn {s, o}, {scheduled, occupied} ->
        {scheduled + s, occupied + o}
      end)

    {div(scheduled, 60_000_000), div(occupied, 60_000_000)}
  end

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
      utilization: ratio(occupied, minutes),
      revenue: Finance.amounts(revenue),
      visits: visits
    }
  end

  def bounds(days, branch) do
    {left, _} = Ritmica.LocalTime.bounds(days.first, branch)
    {_, right} = Ritmica.LocalTime.bounds(days.last, branch)
    {left, right}
  end

  defdelegate minor_integer(amount), to: Finance

  @doc false
  defdelegate ratio(top, bottom), to: Ritmica.ReportMetrics
  defdelegate create_board(actor, org, name), to: Ritmica.Reports.Boards, as: :create

  defdelegate select_board_preset(actor, org, id, preset),
    to: Ritmica.Reports.Boards,
    as: :select_preset

  defdelegate share_board(actor, org, id, revision, account, role),
    to: Ritmica.Reports.Boards,
    as: :share

  defdelegate save_board(actor, org, id, revision, attrs), to: Ritmica.Reports.Boards, as: :save
  defdelegate boards(actor, org), to: Ritmica.Reports.Boards, as: :list
  defdelegate board(actor, org, id), to: Ritmica.Reports.Boards, as: :read

  defdelegate board_card(actor, org, id, number, first, last, filters),
    to: Ritmica.Reports.Boards,
    as: :card

  defdelegate save_branch_overview(actor, org, branch, expected, layout),
    to: Ritmica.Reports.BranchOverviewLayout,
    as: :save

  defdelegate branch_overview(actor, org, branch),
    to: Ritmica.Reports.BranchOverviewLayout,
    as: :read

  defdelegate save_dashboard(actor, org, expected, layout),
    to: Ritmica.Reports.DashboardLayout,
    as: :save

  defdelegate dashboard(actor, org), to: Ritmica.Reports.DashboardLayout, as: :read

  defdelegate queue_export(actor, org, number, first, last, filters),
    to: Ritmica.Reports.Exports,
    as: :queue

  defdelegate download_export(actor, org, id), to: Ritmica.Reports.Exports, as: :download

  defdelegate staff_report(actor, org, branches, first, last, performer),
    to: Ritmica.Reports.Staff,
    as: :read

  defdelegate personal_report(actor, org, branch, first, last),
    to: Ritmica.Reports.Staff,
    as: :personal

  defdelegate analytics(actor, org, scope, first, last, filters),
    to: Ritmica.Reports.Analytics,
    as: :read
end

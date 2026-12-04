defmodule Ritmica.Reports do
  @moduledoc "Branch-local visit cohorts, allocated revenue, and scheduled utilization."
  import Ecto.Query

  alias Ritmica.{Access, CRM, Repo}
  alias Ritmica.Reports.Finance
  alias Ritmica.Scheduling.{Booking, Calendar, Occupancy, Rule}

  def branch(actor, org, id, %Date{} = start, %Date{} = stop) do
    Access.run_in_block(actor, org, :member, :reports_and_payroll, fn member ->
      with :ok <- CRM.staff_manager(member),
           {:ok, days} <- validate_period(start, stop),
           {:ok, branch} <- Access.branch(member, id) do
        {:ok, branch_report(branch, days)}
      end
    end)
  end

  def network(actor, org, %Date{} = start, %Date{} = stop, branch_ids \\ :all) do
    Access.run_in_block(actor, org, :manage, :reports_and_payroll, fn member ->
      with {:ok, days} <- validate_period(start, stop),
           {:ok, selected} <- select_branches(Repo.all(Access.branches(member)), branch_ids) do
        branches = Enum.map(selected, &branch_report(&1, days))
        {:ok, %{branches: branches, totals: totals(branches)}}
      end
    end)
  end

  defp select_branches(branches, :all), do: {:ok, branches}

  defp select_branches(branches, [_ | _] = ids) do
    selected = Enum.filter(branches, &(&1.id in ids))

    if MapSet.new(selected, & &1.id) == MapSet.new(ids),
      do: {:ok, selected},
      else: {:error, :not_found}
  end

  defp select_branches(_, _), do: {:error, :branches_required}

  defdelegate cash_journal(actor, org, start, stop, time_zone), to: Finance

  @doc false
  def validate_period(%Date{} = start, %Date{} = stop) do
    if Date.diff(stop, start) in 0..365,
      do: {:ok, Date.range(start, stop)},
      else: {:error, :invalid_period}
  end

  defp branch_report(branch, days) do
    {left, right} = bounds(days, branch)

    cohort =
      from(b in Booking,
        where:
          b.organization_id == ^branch.organization_id and
            b.branch_id == ^branch.id and b.starts_at >= ^left and b.starts_at < ^right
      )

    visits =
      Repo.all(
        from(b in cohort,
          as: :visit,
          where:
            not b.payment_hold and
              not exists(
                from(child in Booking, where: child.rescheduled_from_id == parent_as(:visit).id)
              ),
          group_by: b.status,
          select: {b.status, count(b.id)}
        )
      )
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

  defdelegate revenue(booking_ids), to: Finance

  defp utilization(branch, days, left, right) do
    first = Date.add(days.first, -1)

    rules =
      Repo.all(
        from(r in Rule,
          where:
            r.organization_id == ^branch.organization_id and
              r.branch_id == ^branch.id and
              (not is_nil(r.weekday) or (r.day >= ^first and r.day <= ^days.last))
        )
      )
      |> Enum.group_by(& &1.performer_id)

    occupied =
      Repo.all(
        from(o in Occupancy,
          as: :occupancy,
          where:
            o.organization_id == ^branch.organization_id and
              o.branch_id == ^branch.id and o.active and o.starts_at < ^right and
              o.ends_at > ^left and
              (exists(
                 from(b in Booking,
                   where:
                     b.occupancy_id == parent_as(:occupancy).id and
                       b.status in [:confirmed, :completed, :no_show] and not b.payment_hold
                 )
               ) or
                 exists(
                   from(s in Ritmica.Scheduling.Session,
                     join: b in Booking,
                     on: b.session_id == s.id,
                     where:
                       s.occupancy_id == parent_as(:occupancy).id and
                         b.status in [:confirmed, :completed, :no_show] and
                         not b.payment_hold
                   )
                 ))
        )
      )
      |> Enum.group_by(& &1.performer_id, fn row ->
        {DateTime.to_unix(row.starts_at, :microsecond),
         DateTime.to_unix(row.ends_at, :microsecond)}
      end)

    {scheduled_us, occupied_us} =
      for {performer, schedule} <- rules,
          day <- days,
          range <- Calendar.working(branch, day, schedule),
          reduce: {0, 0} do
        {scheduled, busy} ->
          {from, to} = range

          use =
            Enum.sum_by(Map.get(occupied, performer, []), fn {a, b} ->
              max(0, min(to, b) - max(from, a))
            end)

          {scheduled + to - from, busy + use}
      end

    {div(scheduled_us, 60_000_000), div(occupied_us, 60_000_000)}
  end

  defp totals(branches) do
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

  defp bounds(days, branch) do
    {left, _} = Calendar.bounds(days.first, branch)
    {_, right} = Calendar.bounds(days.last, branch)
    {left, right}
  end

  defdelegate minor_integer(amount), to: Finance

  @doc false
  def ratio(_, 0), do: nil
  def ratio(top, bottom), do: Decimal.div(Decimal.new(top), Decimal.new(bottom))
end

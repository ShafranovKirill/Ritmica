defmodule Ritmica.Reports do
  @moduledoc "Branch-local visit cohorts, allocated revenue, and scheduled utilization."
  import Ecto.Query

  alias Ritmica.{Access, CRM, Repo}
  alias Ritmica.Reports.Finance
  alias Ritmica.Scheduling.{Booking, Calendar, Occupancy, Rule, Session}

  def branch(actor, org, id, %Date{} = start, %Date{} = stop) do
    Access.run_in_block(actor, org, :reports, :reports_and_payroll, fn member ->
      with :ok <- CRM.staff_manager(member),
           {:ok, days} <- validate_period(start, stop),
           {:ok, branch} <- Ritmica.Scheduling.Scope.branch(member, member.organization_id, id) do
        {:ok, branch_report(branch, days)}
      end
    end)
  end

  def network(actor, org, %Date{} = start, %Date{} = stop, branch_ids \\ :all) do
    Access.run_in_block(actor, org, :network_reports, :reports_and_payroll, fn member ->
      with {:ok, days} <- validate_period(start, stop),
           {:ok, selected} <-
             select_branches(
               Repo.all(Ritmica.Scheduling.Scope.with_schedule_mode(Access.branches(member))),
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
                Repo.all(Ritmica.Scheduling.Scope.with_schedule_mode(Access.branches(member))) do
            day = Calendar.local_date(now, branch)
            {_, midnight} = Calendar.bounds(day, branch)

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
  def validate_period(%Date{} = start, %Date{} = stop) do
    if Date.diff(stop, start) in 0..365,
      do: {:ok, Date.range(start, stop)},
      else: {:error, :invalid_period}
  end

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

  def cohort(branch, left, right) do
    from(b in Booking,
      where:
        b.organization_id == ^branch.organization_id and b.branch_id == ^branch.id and
          b.starts_at >= ^left and b.starts_at < ^right
    )
  end

  def counted(query) do
    from(b in query,
      as: :visit,
      where:
        not b.payment_hold and
          not exists(
            from(child in Booking, where: child.rescheduled_from_id == parent_as(:visit).id)
          )
    )
  end

  def attended(query) do
    from(b in counted(query),
      where: b.attendance == :arrived and b.status in [:confirmed, :completed]
    )
  end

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

  @doc false
  def personal_intervals(branch, days, left, right) do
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

    groups = Ritmica.Scheduling.Window.group_intervals(branch, {left, right})

    # In managed studios a scheduled class reserves the instructor for the group.
    # Legacy studios historically included class intervals in the working day.
    group_windows =
      if branch.schedule_mode, do: Enum.map(groups, &%{&1 | kind: :closed}), else: groups

    local = Ritmica.Scheduling.Window.overlapping(branch, :all, {left, right})
    performers = Enum.uniq(Map.keys(rules) ++ Enum.map(local, & &1.performer_id))

    other_branches =
      if branch.schedule_mode && performers != [] do
        Repo.all(
          from(o in Occupancy,
            where:
              o.organization_id == ^branch.organization_id and o.performer_id in ^performers and
                o.branch_id != ^branch.id and o.active and o.starts_at < ^right and
                o.ends_at > ^left,
            select: %{
              kind: :closed,
              performer_id: o.performer_id,
              starts_at: o.starts_at,
              ends_at: o.ends_at
            }
          )
        )
      else
        []
      end

    windows =
      (local ++ group_windows ++ other_branches)
      |> Enum.group_by(& &1.performer_id)

    performers = (Map.keys(rules) ++ Map.keys(windows)) |> Enum.uniq()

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
                   from(s in Session,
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
      |> Enum.reduce(%{}, fn row, acc ->
        first_day = Calendar.local_date(max_datetime(row.starts_at, left), branch)

        last_day =
          Calendar.local_date(
            DateTime.add(min_datetime(row.ends_at, right), -1, :microsecond),
            branch
          )

        interval =
          {DateTime.to_unix(row.starts_at, :microsecond),
           DateTime.to_unix(row.ends_at, :microsecond)}

        Enum.reduce(Date.range(first_day, last_day), acc, fn day, by_day ->
          Map.update(by_day, {row.performer_id, day}, [interval], &[interval | &1])
        end)
      end)

    for day <- days, into: %{} do
      rows =
        for performer <- performers,
            {a, b} <-
              Calendar.working(
                branch,
                day,
                Map.get(rules, performer, []),
                Map.get(windows, performer, [])
              ) do
          used =
            for {x, y} <- Map.get(occupied, {performer, day}, []),
                l = max(a, x),
                r = min(b, y),
                l < r,
                do: {l, r}

          {performer, {a, b}, used}
        end

      {day, rows}
    end
  end

  defp min_datetime(a, b), do: if(DateTime.before?(a, b), do: a, else: b)
  defp max_datetime(a, b), do: if(DateTime.before?(a, b), do: b, else: a)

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
    {left, _} = Calendar.bounds(days.first, branch)
    {_, right} = Calendar.bounds(days.last, branch)
    {left, right}
  end

  defdelegate minor_integer(amount), to: Finance

  @doc false
  def ratio(_, 0), do: nil
  def ratio(top, bottom), do: Decimal.div(Decimal.new(top), Decimal.new(bottom))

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

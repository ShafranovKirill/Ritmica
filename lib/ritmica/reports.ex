defmodule Ritmica.Reports do
  @moduledoc "Branch-local visit cohorts, allocated revenue, and scheduled utilization."
  import Ecto.Query

  alias Ritmica.{Access, CRM, Repo}
  alias Ritmica.Payments.{Attempt, CashEntry, Refund, Share}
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

  def cash_journal(actor, org, %Date{} = start, %Date{} = stop, time_zone)
      when is_binary(time_zone) do
    Access.run_in_block(actor, org, :manage, :reports_and_payroll, fn _ ->
      with {:ok, days} <- validate_period(start, stop),
           true <- time_zone in Tzdata.zone_list() do
        {left, right} = bounds(days, %{time_zone: time_zone})

        entries =
          Repo.all(
            from(e in CashEntry,
              where:
                e.organization_id == ^org and
                  e.inserted_at >= ^left and e.inserted_at < ^right,
              order_by: e.id
            )
          )

        {:ok,
         %{
           entries: entries,
           totals: amounts(Enum.map(entries, &{&1.currency, &1.kind, &1.amount_minor}))
         }}
      else
        false -> {:error, :invalid_time_zone}
        error -> error
      end
    end)
  end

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

    revenue = revenue(from(b in cohort, select: b.id))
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

  @doc false
  def revenue(booking_ids) do
    shares =
      from(s in Share,
        join: a in Attempt,
        on: s.attempt_id == a.id and s.organization_id == a.organization_id,
        where:
          s.booking_id in subquery(booking_ids) and a.status == :succeeded and
            (s.active or not is_nil(a.released_at))
      )

    charges =
      Repo.all(
        from([s, a] in shares,
          group_by: a.currency,
          select: {a.currency, type(^"charge", :string), sum(s.amount_minor)}
        )
      )

    refunds =
      Repo.all(
        from([s, a] in shares,
          join: r in Refund,
          on:
            r.attempt_id == a.id and r.organization_id == a.organization_id and
              (r.share_id == s.id or is_nil(r.share_id)),
          where: r.status == :succeeded,
          group_by: a.currency,
          select:
            {a.currency, type(^"refund", :string),
             sum(
               fragment(
                 "CASE WHEN ? IS NULL THEN ? ELSE ? END",
                 r.share_id,
                 s.amount_minor,
                 r.amount_minor
               )
             )}
        )
      )

    amounts(charges ++ refunds)
  end

  defp amounts(entries) do
    entries
    |> Enum.group_by(&elem(&1, 0))
    |> Map.new(fn {currency, rows} ->
      charges =
        Enum.sum_by(rows, fn {_, kind, amount} ->
          if kind in [:charge, "charge"], do: minor_integer(amount), else: 0
        end)

      refunds =
        Enum.sum_by(rows, fn {_, kind, amount} ->
          if kind in [:refund, "refund"], do: minor_integer(amount), else: 0
        end)

      {currency, %{charged_minor: charges, refunded_minor: refunds, net_minor: charges - refunds}}
    end)
  end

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
      revenue: amounts(revenue),
      visits: visits
    }
  end

  defp bounds(days, branch) do
    {left, _} = Calendar.bounds(days.first, branch)
    {_, right} = Calendar.bounds(days.last, branch)
    {left, right}
  end

  @doc false
  def minor_integer(%Decimal{} = amount), do: Decimal.to_integer(amount)
  def minor_integer(amount) when is_integer(amount), do: amount

  @doc false
  def ratio(_, 0), do: nil
  def ratio(top, bottom), do: Decimal.div(Decimal.new(top), Decimal.new(bottom))
end

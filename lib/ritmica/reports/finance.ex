defmodule Ritmica.Reports.Finance do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Repo, Reports}
  alias Ritmica.Payments.{Attempt, CashEntry, Refund, Share}
  alias Ritmica.Scheduling.Calendar

  def cash_journal(actor, org, %Date{} = start, %Date{} = stop, time_zone)
      when is_binary(time_zone) do
    Access.run_in_block(actor, org, :manage, :reports_and_payroll, fn _ ->
      with {:ok, days} <- Reports.validate_period(start, stop),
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
  def revenue(booking_ids) do
    from(s in Share, where: s.booking_id in subquery(booking_ids))
    |> allocated()
    |> grouped(dynamic([s, a], a.currency))
    |> Enum.map(fn {_key, currency, kind, amount} -> {currency, kind, amount} end)
    |> amounts()
  end

  def with_revenue(cohort) do
    eligible = from(s in allocated(Share), where: s.booking_id == parent_as(:paid_visit).id)
    from(b in cohort, as: :paid_visit, where: exists(subquery(eligible)))
  end

  def by_visit(cohort, :booking) do
    grouped_visits(from(b in cohort, select: %{id: b.id, bucket: b.id}))
  end

  def by_visit(cohort, zone) do
    grouped_visits(
      from(b in cohort,
        select: %{
          id: b.id,
          bucket: fragment("timezone(?, ? AT TIME ZONE 'UTC')::date", ^zone, b.starts_at)
        }
      )
    )
  end

  def grouped_visits(visits) do
    allocated(Share)
    |> join(:inner, [s, a], b in subquery(visits), on: b.id == s.booking_id)
    |> grouped(dynamic([s, a, b], b.bucket))
    |> Enum.group_by(&elem(&1, 0), fn {_key, currency, kind, amount} ->
      {currency, kind, amount}
    end)
    |> Map.new(fn {bucket, rows} -> {bucket, amounts(rows)} end)
  end

  defp allocated(query) do
    from(s in query,
      join: a in Attempt,
      on: s.attempt_id == a.id and s.organization_id == a.organization_id,
      where: a.status == :succeeded and (s.active or not is_nil(a.released_at))
    )
  end

  defp grouped(shares, key) do
    currency = dynamic([_, a], a.currency)
    grouping = [key, currency]
    charged = dynamic([s], sum(s.amount_minor))

    charges =
      shares
      |> group_by(^grouping)
      |> select(^%{key: key, currency: currency, amount: charged})
      |> Repo.all()
      |> Enum.map(&{&1.key, &1.currency, :charge, &1.amount})

    refunded =
      dynamic(
        [s, refund: r],
        sum(
          fragment(
            "CASE WHEN ? IS NULL THEN ? ELSE ? END",
            r.share_id,
            s.amount_minor,
            r.amount_minor
          )
        )
      )

    refunds =
      from([s, a] in shares,
        join: r in Refund,
        as: :refund,
        on:
          r.attempt_id == a.id and r.organization_id == a.organization_id and
            (r.share_id == s.id or is_nil(r.share_id)),
        where: r.status == :succeeded
      )
      |> group_by(^grouping)
      |> select(^%{key: key, currency: currency, amount: refunded})
      |> Repo.all()
      |> Enum.map(&{&1.key, &1.currency, :refund, &1.amount})

    charges ++ refunds
  end

  def amounts(entries) do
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

  defp bounds(days, branch) do
    {left, _} = Calendar.bounds(days.first, branch)
    {_, right} = Calendar.bounds(days.last, branch)
    {left, right}
  end

  @doc false
  def minor_integer(%Decimal{} = amount), do: Decimal.to_integer(amount)
  def minor_integer(amount) when is_integer(amount), do: amount
end

defmodule Ritmica.Reports.PassFacts do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Customers.Customer
  alias Ritmica.Payments.{Attempt, Pass, PassEntry}
  alias Ritmica.Reports.CardRows

  def customers(member, b, left, right) do
    passes =
      Repo.all(
        from(p in Pass,
          join: c in Customer,
          on: c.id == p.customer_id and c.organization_id == p.organization_id,
          where:
            p.organization_id == ^b.organization_id and c.branch_id == ^b.id and
              p.inserted_at < ^right,
          order_by: [p.customer_id, p.inserted_at, p.id],
          select: {p.customer_id, p.id, p.inserted_at, p.expires_at, p.attempt_id}
        )
      )

    by_client = Enum.group_by(passes, &elem(&1, 0))

    visits =
      Repo.all(
        from(
          v in Ritmica.VisitFacts.attended(Ritmica.Scheduling.ReportFacts.cohort(b, left, right)),
          select: {v.customer_id, v.id, v.starts_at}
        )
      )

    cash =
      Repo.all(
        from([e, a, c] in Ritmica.Payments.Queries.scoped_cash_entries(member),
          where: c.branch_id == ^b.id and e.inserted_at >= ^left and e.inserted_at < ^right,
          select: {a.customer_id, e.id, e.inserted_at, e.currency, e.kind, e.amount_minor, a.kind}
        )
      )

    visits =
      for {client, id, at} <- visits,
          do: CardRows.row(id, at, holder(by_client[client], at), "visits", 1)

    cash =
      for {client, id, at, currency, kind, amount, product} <- cash do
        group = if product == :package, do: "pass_holder", else: holder(by_client[client], at)
        CardRows.row(id, at, group, currency, if(kind == :refund, do: -amount, else: amount))
      end

    purchases =
      for {_, history} <- by_client,
          {{_, id, at, _, _}, index} <-
            history |> Enum.reject(&is_nil(elem(&1, 4))) |> Enum.with_index(),
          within?(at, left, right),
          do: CardRows.row(id, at, "repeat_purchase", "passes", if(index > 0, do: 1, else: 0), 1)

    visits ++ cash ++ purchases
  end

  defp holder(history, at) do
    if Enum.any?(history || [], fn {_, _, issued, expiry, _} ->
         not DateTime.after?(issued, at) and (is_nil(expiry) or DateTime.before?(at, expiry))
       end), do: "pass_holder", else: "no_pass"
  end

  def read(number, branch, left, right) do
    cutoff = if DateTime.before?(right, DateTime.utc_now()), do: right, else: DateTime.utc_now()

    balances =
      from(e in PassEntry,
        where: e.organization_id == ^branch.organization_id and e.inserted_at < ^cutoff,
        group_by: e.pass_id,
        select: %{id: e.pass_id, remaining: type(sum(e.delta), :integer)}
      )

    passes =
      from(p in Pass,
        join: c in Customer,
        on: c.organization_id == p.organization_id and c.id == p.customer_id,
        join: b in subquery(balances),
        on: b.id == p.id,
        left_join: a in Attempt,
        on:
          a.organization_id == p.organization_id and a.id == p.attempt_id and
            a.status == :succeeded,
        where:
          p.organization_id == ^branch.organization_id and c.branch_id == ^branch.id and
            p.inserted_at < ^cutoff,
        select: %{
          id: p.id,
          customer: c.id,
          issued: p.inserted_at,
          expires: p.expires_at,
          total: p.total,
          service: p.service_id,
          remaining: b.remaining,
          price: a.amount_minor,
          currency: a.currency
        }
      )
      |> Repo.all()

    rates = if number == 43, do: expiry_rates(passes, branch, cutoff), else: %{}

    Enum.flat_map(passes, fn p ->
      case number do
        41 ->
          if within?(p.issued, left, right) and p.price do
            group = "package_#{p.service || "any"}"

            [
              CardRows.row(p.id, p.issued, "#{group}_sold", "passes", 1),
              CardRows.row(
                p.id,
                p.issued,
                "#{group}_completed",
                "passes",
                if(p.remaining == 0, do: 1, else: 0),
                1
              ),
              CardRows.row(
                p.id,
                p.issued,
                "package_#{p.service || "any"}",
                "visits",
                p.total - p.remaining,
                p.total
              )
            ]
          else
            []
          end

        42 ->
          if within?(p.expires, left, right) and p.remaining > 0 do
            [CardRows.row(p.id, p.expires, "unused", "visits", p.remaining)]
          else
            []
          end

        43 ->
          if within?(p.expires, left, right) and p.remaining > 0 and p.price do
            estimate = DateTime.after?(p.expires, cutoff)

            amount = div(p.price * p.remaining, p.total)

            row =
              CardRows.row(
                p.id,
                p.expires,
                if(estimate, do: "at_risk", else: "expired"),
                p.currency,
                amount
              )

            case {estimate, rates[p.currency]} do
              {true, {lost, base}} when base > 0 ->
                expected = div(amount * lost, base)
                [row, CardRows.row(p.id, p.expires, "estimated_expiry", p.currency, expected)]

              _ ->
                [row]
            end
          else
            []
          end

        47 ->
          issued =
            if within?(p.issued, left, right),
              do: [
                CardRows.row(
                  p.id,
                  p.issued,
                  if(p.price, do: "sold", else: "issued"),
                  "passes",
                  1
                )
              ],
              else: []

          expired =
            if within?(p.expires, left, cutoff),
              do: [CardRows.row(p.id, p.expires, "expired", "passes", 1)],
              else: []

          issued ++ expired

        58 ->
          at = DateTime.add(cutoff, -1, :microsecond)

          if (p.price && p.remaining > 0) and not DateTime.before?(at, left) and
               (is_nil(p.expires) or DateTime.after?(p.expires, at)) do
            [
              CardRows.row(
                p.id,
                at,
                "pass_obligation",
                p.currency,
                div(p.price * p.remaining, p.total)
              )
            ]
          else
            []
          end

        46 ->
          at = DateTime.add(cutoff, -1, :microsecond)

          if p.remaining > 0 and (is_nil(p.expires) or DateTime.after?(p.expires, at)) and
               not DateTime.before?(at, left) do
            [
              CardRows.row(p.id, at, "active", "passes", 1),
              CardRows.row(p.id, at, "remaining", "visits", p.remaining)
            ]
          else
            []
          end
      end
    end)
  end

  defp expiry_rates(passes, branch, cutoff) do
    alias Ritmica.LocalTime, as: Calendar
    month = cutoff |> Calendar.local_date(branch) |> Date.beginning_of_month()
    first = Date.shift(month, month: -3)

    eligible =
      Enum.filter(passes, fn p ->
        p.price && p.expires &&
          Calendar.local_date(p.expires, branch) in Date.range(first, Date.add(month, -1))
      end)

    ids = Enum.map(eligible, & &1.id)

    ledger =
      Repo.all(
        from(e in PassEntry,
          where:
            e.organization_id == ^branch.organization_id and e.pass_id in ^ids and
              e.inserted_at < ^cutoff,
          select: {e.pass_id, e.inserted_at, e.delta}
        )
      )
      |> Enum.group_by(&elem(&1, 0))

    Enum.reduce(eligible, %{}, fn p, acc ->
      {start, _} =
        p.expires
        |> Calendar.local_date(branch)
        |> Date.beginning_of_month()
        |> Calendar.bounds(branch)

      events = ledger[p.id] || []
      opening = balance_before(events, start)

      if opening > 0 do
        lost = div(p.price * min(opening, balance_before(events, p.expires)), p.total)
        base = div(p.price * opening, p.total)
        Map.update(acc, p.currency, {lost, base}, fn {l, b} -> {l + lost, b + base} end)
      else
        acc
      end
    end)
  end

  defp balance_before(events, at),
    do:
      Enum.sum_by(events, fn {_, time, delta} ->
        if DateTime.before?(time, at), do: delta, else: 0
      end)

  defp within?(nil, _, _), do: false

  defp within?(at, left, right),
    do: not DateTime.before?(at, left) and DateTime.before?(at, right)
end

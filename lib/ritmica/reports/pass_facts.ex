defmodule Ritmica.Reports.PassFacts do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Customers.Customer
  alias Ritmica.Payments.{Attempt, Pass, PassEntry}
  alias Ritmica.Reports.CardQuery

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

    Enum.flat_map(passes, fn p ->
      case number do
        41 ->
          if within?(p.issued, left, right) and p.price do
            [
              CardQuery.row(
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
            [CardQuery.row(p.id, p.expires, "unused", "visits", p.remaining)]
          else
            []
          end

        43 ->
          if within?(p.expires, left, right) and p.remaining > 0 and p.price do
            estimate = DateTime.after?(p.expires, cutoff)

            [
              CardQuery.row(
                p.id,
                p.expires,
                if(estimate, do: "at_risk", else: "expired"),
                p.currency,
                div(p.price * p.remaining, p.total)
              )
            ]
          else
            []
          end

        47 ->
          issued =
            if within?(p.issued, left, right),
              do: [
                CardQuery.row(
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
              do: [CardQuery.row(p.id, p.expires, "expired", "passes", 1)],
              else: []

          issued ++ expired

        46 ->
          at = DateTime.add(cutoff, -1, :microsecond)

          if p.remaining > 0 and (is_nil(p.expires) or DateTime.after?(p.expires, at)) and
               not DateTime.before?(at, left) do
            [
              CardQuery.row(p.id, at, "active", "passes", 1),
              CardQuery.row(p.id, at, "remaining", "visits", p.remaining)
            ]
          else
            []
          end
      end
    end)
  end

  defp within?(nil, _, _), do: false

  defp within?(at, left, right),
    do: not DateTime.before?(at, left) and DateTime.before?(at, right)
end

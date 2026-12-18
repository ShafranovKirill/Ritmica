defmodule Ritmica.Payments.PassLedger do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Payments.{Attempt, Pass, PassEntry, PassRenewals}

  def issues(b, right) do
    org = b.organization_id

    Repo.all(
      from(p in Pass,
        join: c in subquery(Ritmica.Customers.ReportLinks.for_organization(org)),
        on: c.id == p.customer_id and c.organization_id == p.organization_id,
        where:
          p.organization_id == ^b.organization_id and c.branch_id == ^b.id and
            p.inserted_at < ^right,
        order_by: [p.customer_id, p.inserted_at, p.id],
        select: {p.customer_id, p.id, p.inserted_at, p.expires_at, p.attempt_id}
      )
    )
  end

  def pass_balances(branch, cutoff) do
    org = branch.organization_id

    balances =
      from(e in PassEntry,
        where: e.organization_id == ^branch.organization_id and e.inserted_at < ^cutoff,
        group_by: e.pass_id,
        select: %{id: e.pass_id, remaining: type(sum(e.delta), :integer)}
      )

    from(p in Pass,
      join: c in subquery(Ritmica.Customers.ReportLinks.for_organization(org)),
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
  end

  def pass_changes(branch, ids, cutoff) do
    Repo.all(
      from(e in PassEntry,
        where:
          e.organization_id == ^branch.organization_id and e.pass_id in ^ids and
            e.inserted_at < ^cutoff,
        select: {e.pass_id, e.inserted_at, e.delta}
      )
    )
  end

  def renewal_sales(org, branches, left, right, tracking) do
    now = DateTime.utc_now()
    mature_at = DateTime.add(now, -PassRenewals.window_days(), :day)
    branch_ids = Enum.map(branches, & &1.id)

    next_sales =
      from(n in PassRenewals.paid(Pass),
        join: c in subquery(Ritmica.Customers.ReportLinks.for_organization(org)),
        on: c.id == n.customer_id and c.organization_id == ^org,
        where: n.organization_id == ^org and not is_nil(n.renewed_from_id),
        distinct: n.renewed_from_id,
        order_by: [n.inserted_at, n.id],
        select: %{
          id: n.id,
          previous: n.renewed_from_id,
          attempt: n.attempt_id,
          purchased_at: n.inserted_at,
          branch_id: c.branch_id
        }
      )

    from(p in PassRenewals.paid(Pass),
      join: c in subquery(Ritmica.Customers.ReportLinks.for_organization(org)),
      on: c.id == p.customer_id and c.organization_id == p.organization_id,
      where:
        p.organization_id == ^org and c.branch_id in ^branch_ids and
          not is_nil(p.service_id) and p.expires_at > ^left and
          p.expires_at <= ^right and p.expires_at <= ^now,
      left_join: n in subquery(next_sales),
      on: n.previous == p.id,
      select: %{
        id: p.id,
        origin_branch_id: c.branch_id,
        expires_at: p.expires_at,
        attempt_id: p.attempt_id,
        next_id: n.id,
        next_attempt_id: n.attempt,
        purchased_at: n.purchased_at,
        branch_id: n.branch_id,
        tracked: p.expires_at >= ^tracking,
        mature: p.expires_at <= ^mature_at
      }
    )
  end
end

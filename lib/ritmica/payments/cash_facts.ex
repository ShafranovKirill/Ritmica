defmodule Ritmica.Payments.CashFacts do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Payments.{CashEntry, Queries}

  def journal_entries(org, left, right) do
    Repo.all(
      from(e in CashEntry,
        where:
          e.organization_id == ^org and
            e.inserted_at >= ^left and e.inserted_at < ^right,
        order_by: e.id
      )
    )
  end

  def products(member, branch, left, right) do
    from([e, a, c] in Queries.scoped_cash_entries(member),
      where: c.branch_id == ^branch.id and e.inserted_at >= ^left and e.inserted_at < ^right,
      select:
        {e.id, e.inserted_at, a.kind, e.kind, e.amount_minor, e.currency,
         fragment("?->>'product'", a.package_terms)}
    )
    |> Repo.all()
  end

  def cash_by_actor(member, b, left, right) do
    from([e, _, c] in Queries.scoped_cash_entries(member),
      where: c.branch_id == ^b.id and e.inserted_at >= ^left and e.inserted_at < ^right,
      select: {e.id, e.actor_id, e.inserted_at, e.kind, e.currency, e.amount_minor}
    )
    |> Repo.all()
  end

  def cash_methods(member, b, left, right) do
    from([e, a, c] in Queries.scoped_cash_entries(member),
      where: c.branch_id == ^b.id and e.inserted_at >= ^left and e.inserted_at < ^right,
      select: {e.id, e.inserted_at, e.currency, e.kind, e.amount_minor, a.kind, a.id}
    )
    |> Repo.all()
  end

  def campaign_cash(member, customers, ids, earliest, finish) do
    Repo.all(
      from([e, a, cust] in Queries.scoped_cash_entries(member),
        where:
          cust.person_id in ^customers and cust.branch_id in ^ids and e.inserted_at >= ^earliest and
            e.inserted_at < ^finish and
            fragment("coalesce(?->>'product','') <> 'certificate'", a.package_terms),
        select:
          {cust.person_id, e.id, e.inserted_at, e.currency, e.kind, e.amount_minor,
           cust.branch_id}
      )
    )
  end

  def cohort_cash(member, clients, ids, finish) do
    from([e, a, c] in Queries.scoped_cash_entries(member),
      where: c.person_id in ^clients and c.branch_id in ^ids and e.inserted_at <= ^finish,
      select: {c.person_id, e.inserted_at, e.currency, e.kind, e.amount_minor}
    )
    |> Repo.all()
  end

  def customer_cash(member, b, left, right) do
    Repo.all(
      from([e, a, c] in Queries.scoped_cash_entries(member),
        where: c.branch_id == ^b.id and e.inserted_at >= ^left and e.inserted_at < ^right,
        select: {a.customer_id, e.id, e.inserted_at, e.currency, e.kind, e.amount_minor, a.kind}
      )
    )
  end
end

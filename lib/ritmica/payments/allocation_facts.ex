defmodule Ritmica.Payments.AllocationFacts do
  @moduledoc false
  import Ecto.Query
  require Ritmica.VisitFacts
  alias Ritmica.Repo
  alias Ritmica.Payments.{Attempt, Share, CertificateEntry, Visit}

  def certificate_balances(b, cutoff) do
    from(e in Ritmica.Payments.CertificateEntry,
      join: card in Ritmica.Payments.Certificate,
      on: card.id == e.certificate_id and card.organization_id == e.organization_id,
      where:
        e.organization_id == ^b.organization_id and card.account_branch_id == ^b.id and
          e.inserted_at < ^cutoff,
      group_by: [card.id, card.currency],
      select: {card.id, card.currency, type(sum(e.delta_minor), :integer)}
    )
    |> Repo.all()
  end

  def booking_balances(cohort, now) do
    ids = from(b in cohort, select: b.id)

    charges =
      from(s in Share,
        join: a in Attempt,
        on: a.organization_id == s.organization_id and a.id == s.attempt_id,
        where: s.booking_id in subquery(ids) and s.active and a.status == :succeeded,
        group_by: s.booking_id,
        select: %{id: s.booking_id, value: type(sum(s.amount_minor), :integer)}
      )

    links =
      from(s in Share,
        join: a in Attempt,
        on: a.id == s.attempt_id and a.organization_id == s.organization_id,
        where:
          s.booking_id in subquery(ids) and s.active and a.status == :pending and a.kind == :link,
        group_by: s.booking_id,
        select: %{id: s.booking_id, value: type(sum(s.amount_minor), :integer)}
      )

    credits =
      from(e in CertificateEntry,
        where: e.booking_id in subquery(ids),
        group_by: e.booking_id,
        select: %{id: e.booking_id, value: type(0 - sum(e.delta_minor), :integer)}
      )

    from(b in Ritmica.VisitFacts.counted(cohort),
      left_join: c in subquery(charges),
      on: c.id == b.id,
      left_join: link in subquery(links),
      on: link.id == b.id,
      left_join: e in subquery(credits),
      on: e.id == b.id,
      left_join: v in Visit,
      on: v.booking_id == b.id and v.organization_id == b.organization_id,
      select:
        {b.id, b.starts_at, b.ends_at, b.status, Ritmica.VisitFacts.credited(b, ^now),
         b.price_minor, b.currency, coalesce(c.value, 0), coalesce(e.value, 0), v.status,
         coalesce(link.value, 0)}
    )
    |> Repo.all()
  end

  def with_pass_usage(query) do
    from(v in query,
      left_join: usage in Visit,
      as: :pass_usage,
      on: usage.organization_id == v.organization_id and usage.booking_id == v.id
    )
  end
end

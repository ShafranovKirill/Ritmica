defmodule Ritmica.Registries.Finance do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Customers
  alias Ritmica.Payments.{Attempt, Certificate, Pass, Receipt, Refund, Share}
  alias Ritmica.VisitFacts

  def query(member, :payments, branch, status) do
    org = member.organization_id
    bookings = booking_ids(member, branch)

    customers = customer_ids(member, branch)

    # A released attempt keeps its original shares for reconciliation. For a live
    # allocation only the current share counts after a booking is rescheduled.
    from(a in Attempt,
      left_join: s in Share,
      on: s.attempt_id == a.id and s.organization_id == a.organization_id,
      where: a.organization_id == ^org,
      where:
        (s.booking_id in subquery(bookings) and (s.active or not is_nil(a.released_at))) or
          ((a.kind == :package or fragment("?->>'product' = 'certificate'", a.package_terms)) and
             a.customer_id in subquery(customers)),
      group_by: a.id,
      select: %{
        id: a.id,
        currency: a.currency,
        amount_minor: type(coalesce(sum(s.amount_minor), a.amount_minor), :integer),
        released_at: a.released_at,
        status: a.status,
        kind: a.kind,
        inserted_at: a.inserted_at
      }
    )
    |> with_status(status)
  end

  def query(member, :receipts, branch, status) do
    org = member.organization_id
    bookings = booking_ids(member, branch)

    shares =
      from(s in Share,
        where: s.organization_id == ^org and s.booking_id in subquery(bookings),
        select: s.id
      )

    customers = customer_ids(member, branch)

    from(r in Receipt,
      as: :receipt,
      join: a in Attempt,
      on: a.organization_id == r.organization_id and a.id == r.attempt_id,
      left_join: f in Refund,
      on: f.organization_id == r.organization_id and f.id == r.refund_id,
      where: r.organization_id == ^org,
      where:
        coalesce(r.share_id, f.share_id) in subquery(shares) or
          ((a.kind == :package or fragment("?->>'product' = 'certificate'", a.package_terms)) and
             a.customer_id in subquery(customers)) or
          (is_nil(r.share_id) and is_nil(f.share_id) and
             exists(
               from(s in Share,
                 where:
                   s.attempt_id == parent_as(:receipt).attempt_id and s.id in subquery(shares)
               )
             ) and
             not exists(
               from(s in Share,
                 where:
                   s.attempt_id == parent_as(:receipt).attempt_id and s.id not in subquery(shares)
               )
             )),
      select: %{
        id: r.id,
        attempt_id: r.attempt_id,
        share_id: r.share_id,
        external_id: r.external_id,
        manual: fragment("?->>'mode' = 'manual'", r.payload),
        kind: r.kind,
        status: r.status,
        amount_minor: r.amount_minor,
        currency: a.currency,
        inserted_at: r.inserted_at
      }
    )
    |> with_status(status)
  end

  def query(member, :passes, branch, status) do
    customers = customer_ids(member, branch)

    from(p in Pass,
      join: person in Ritmica.Payments.Directory.Customer,
      on: person.id == p.customer_id and person.organization_id == p.organization_id,
      where: p.customer_id in subquery(customers),
      select:
        map(p, [:id, :customer_id, :service_id, :total, :available, :expires_at, :inserted_at])
    )
    |> select_merge([_, person], %{customer_name: person.name})
    |> with_benefit_status(status, :available, not_expired_pass())
  end

  def query(member, :certificates, branch, status) do
    customers = customer_ids(member, branch)

    from(c in Certificate,
      join: person in Ritmica.Payments.Directory.Customer,
      on: person.id == c.customer_id and person.organization_id == c.organization_id,
      where: c.customer_id in subquery(customers),
      select:
        map(c, [
          :id,
          :customer_id,
          :nominal_minor,
          :available_minor,
          :currency,
          :policy,
          :inserted_at
        ])
    )
    |> select_merge([_, person], %{customer_name: person.name})
    |> with_benefit_status(status, :available_minor, not_expired_certificate(member, branch))
  end

  defp with_benefit_status(query, nil, _, _), do: query

  defp with_benefit_status(query, :available, field, current),
    do: where(query, ^dynamic([r], ^current and field(r, ^field) > 0))

  defp with_benefit_status(query, :depleted, field, current),
    do: where(query, ^dynamic([r], ^current and field(r, ^field) == 0))

  defp with_benefit_status(query, :expired, _, current),
    do: where(query, ^dynamic(not (^current)))

  defp not_expired_pass do
    now = DateTime.utc_now()
    dynamic([p], is_nil(p.expires_at) or p.expires_at > ^now)
  end

  defp not_expired_certificate(member, branch) do
    zone =
      if branch do
        {:ok, location} = Ritmica.Access.branch(member, branch)
        location.time_zone
      else
        "Etc/UTC"
      end

    today = zone |> DateTime.now!() |> DateTime.to_date() |> Date.to_iso8601()

    dynamic(
      [c],
      fragment("?->>'expires_on' IS NULL OR ?->>'expires_on' >= ?", c.policy, c.policy, ^today)
    )
  end

  defp with_status(query, nil), do: query
  defp with_status(query, status), do: where(query, [r], r.status == ^status)

  defp booking_ids(member, branch),
    do: member |> VisitFacts.scoped_bookings() |> in_branch(branch)

  defp customer_ids(member, branch),
    do: member |> Customers.scoped_customers() |> in_branch(branch)

  defp in_branch(query, nil), do: select(query, [r], r.id)
  defp in_branch(query, branch), do: from(r in query, where: r.branch_id == ^branch, select: r.id)
end

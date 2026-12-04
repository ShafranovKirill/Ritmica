defmodule Ritmica.Registries do
  @moduledoc "Bounded staff lists for financial and access records without a public projection."
  import Ecto.Query

  alias Ritmica.{Access, Audit, Customers, DataExchange, Payroll, Repo}
  alias Ritmica.Analytics.Connection
  alias Ritmica.Campaigns.Campaign
  alias Ritmica.CRM.Segment
  alias Ritmica.Identity.Invitation
  alias Ritmica.Notifications.{Delivery, Rule}
  alias Ritmica.Payments.{Attempt, Certificate, Pass, Receipt, Share}
  alias Ritmica.Scheduling.{Booking, Event, Journal}
  alias Ritmica.Waitlist.Entry

  @optional %{
    segments: :crm,
    campaigns: :crm,
    advertising: :advertising,
    payroll: :reports_and_payroll
  }
  @kinds [
    :invitations,
    :payments,
    :receipts,
    :passes,
    :certificates,
    :segments,
    :campaigns,
    :advertising,
    :payroll,
    :deliveries,
    :audit,
    :exchange,
    :waitlist
  ]
  @max_id 9_223_372_036_854_775_807

  def list(actor, org, kind, opts \\ %{})

  def list(actor, org, kind, opts) when kind in @kinds and is_map(opts) do
    limit = Map.get(opts, :limit, 30)
    cursor = Map.get(opts, :after_id, 0)
    branch = Map.get(opts, :branch_id)
    status = Map.get(opts, :status)

    with true <- Map.keys(opts) -- [:limit, :after_id, :branch_id, :status] == [],
         true <- is_integer(limit) and limit in 1..100,
         true <- is_integer(cursor) and cursor in 0..@max_id,
         true <- is_nil(branch) or (is_integer(branch) and branch in 1..@max_id),
         :ok <- validate_status(kind, status),
         :ok <- supports_branch(kind, branch) do
      scoped(actor, org, kind, fn member ->
        with :ok <- authorize(member, kind),
             :ok <- validate_branch(member, branch) do
          query = query(member, kind, branch, status)

          results =
            Repo.all(
              from(r in query, where: r.id > ^cursor, order_by: [asc: r.id], limit: ^(limit + 1))
            )

          entries = Enum.take(results, limit)
          next = if length(results) > limit, do: List.last(entries).id

          {:ok,
           %{
             rows: entries,
             next: next,
             order: :id,
             filters: Map.take(opts, [:branch_id, :status])
           }}
        end
      end)
    else
      false -> {:error, :invalid_filters}
      error -> error
    end
  end

  def list(_, _, _, _), do: {:error, :invalid_filters}

  defp scoped(actor, org, kind, fun) when is_map_key(@optional, kind),
    do: Access.run_in_block(actor, org, :member, Map.fetch!(@optional, kind), fun)

  defp scoped(actor, org, _, fun), do: Access.run(actor, org, :member, fun)

  defp authorize(%{role: :owner}, _), do: :ok

  defp authorize(%{role: :admin, refund_payments: true}, kind)
       when kind in [:payments, :receipts], do: :ok

  defp authorize(%{role: :admin}, kind)
       when kind in [:passes, :certificates, :exchange, :waitlist], do: :ok

  defp authorize(%{role: :admin, manage_notifications: true}, :deliveries), do: :ok
  defp authorize(_, _), do: {:error, :forbidden}

  defp validate_status(_, nil), do: :ok

  defp validate_status(:invitations, status)
       when status in [:pending, :revoked, :accepted, :expired], do: :ok

  defp validate_status(kind, status)
       when kind in [:payments, :receipts] and
              status in [:pending, :succeeded, :canceled, :review],
       do: :ok

  defp validate_status(:deliveries, status)
       when status in [:pending, :sending, :accepted, :delivered, :skipped, :failed, :unknown],
       do: :ok

  defp validate_status(:advertising, status) when status in [:active, :inactive], do: :ok
  defp validate_status(:exchange, status) when status in [:import, :export], do: :ok
  defp validate_status(:waitlist, status) when status in [:open, :closed], do: :ok
  defp validate_status(_, _), do: {:error, :invalid_filters}

  defp supports_branch(kind, branch)
       when kind in [:segments, :campaigns, :advertising, :audit] and not is_nil(branch),
       do: {:error, :invalid_filters}

  defp supports_branch(_, _), do: :ok

  defp validate_branch(_, nil), do: :ok

  defp validate_branch(member, branch),
    do: with({:ok, _} <- Access.branch(member, branch), do: :ok)

  defp query(member, :invitations, branch, status) do
    org = member.organization_id

    query =
      from(i in Invitation,
        where: i.organization_id == ^org,
        select: map(i, [:id, :account_id, :role, :expires_at, :accepted_at, :revoked_at])
      )

    query =
      if branch do
        grants =
          from(g in "invitation_branches",
            where: g.organization_id == ^org and g.branch_id == ^branch,
            select: g.invitation_id
          )

        where(query, [i], i.id in subquery(grants) or i.role == :owner)
      else
        query
      end

    now = DateTime.utc_now()

    case status do
      :revoked ->
        where(query, [i], not is_nil(i.revoked_at))

      :accepted ->
        where(query, [i], not is_nil(i.accepted_at))

      :expired ->
        where(query, [i], is_nil(i.revoked_at) and is_nil(i.accepted_at) and i.expires_at <= ^now)

      :pending ->
        where(query, [i], is_nil(i.revoked_at) and is_nil(i.accepted_at) and i.expires_at > ^now)

      nil ->
        query
    end
  end

  defp query(member, :payments, branch, status) do
    org = member.organization_id
    bookings = booking_ids(member, branch)

    # A released attempt keeps its original shares for reconciliation. For a live
    # allocation only the current share counts after a booking is rescheduled.
    from(a in Attempt,
      join: s in Share,
      on: s.attempt_id == a.id and s.organization_id == a.organization_id,
      where: a.organization_id == ^org and s.booking_id in subquery(bookings),
      where: s.active or not is_nil(a.released_at),
      group_by: a.id,
      select: %{
        id: a.id,
        currency: a.currency,
        amount_minor: type(sum(s.amount_minor), :integer),
        status: a.status,
        kind: a.kind,
        inserted_at: a.inserted_at
      }
    )
    |> with_status(status)
  end

  defp query(member, :receipts, branch, status) do
    org = member.organization_id
    bookings = booking_ids(member, branch)

    shares =
      from(s in Share,
        where: s.organization_id == ^org and s.booking_id in subquery(bookings),
        select: s.id
      )

    from(r in Receipt,
      join: a in Attempt,
      on: a.organization_id == r.organization_id and a.id == r.attempt_id,
      where: r.organization_id == ^org and r.share_id in subquery(shares),
      select: %{
        id: r.id,
        attempt_id: r.attempt_id,
        share_id: r.share_id,
        kind: r.kind,
        status: r.status,
        amount_minor: r.amount_minor,
        currency: a.currency,
        inserted_at: r.inserted_at
      }
    )
    |> with_status(status)
  end

  defp query(member, :passes, branch, _) do
    customers = customer_ids(member, branch)

    from(p in Pass,
      where: p.customer_id in subquery(customers),
      select:
        map(p, [:id, :customer_id, :service_id, :total, :available, :expires_at, :inserted_at])
    )
  end

  defp query(member, :certificates, branch, _) do
    customers = customer_ids(member, branch)

    from(c in Certificate,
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
  end

  defp query(member, :segments, _, _) do
    from(s in Segment,
      where: s.organization_id == ^member.organization_id,
      select: map(s, [:id, :name])
    )
  end

  defp query(member, :campaigns, _, _) do
    from(c in Campaign,
      where: c.organization_id == ^member.organization_id,
      select: map(c, [:id, :segment_id, :channel, :inserted_at])
    )
  end

  defp query(member, :advertising, _, status) do
    query =
      from(c in Connection,
        where: c.organization_id == ^member.organization_id,
        select: map(c, [:id, :counter_id, :time_zone, :currency, :active, :inserted_at])
      )

    if status, do: where(query, [c], c.active == ^(status == :active)), else: query
  end

  defp query(member, :payroll, branch, _) do
    branches = branches(member, branch)

    from(s in Payroll,
      where: s.organization_id == ^member.organization_id and s.branch_id in subquery(branches),
      select:
        map(s, [
          :id,
          :branch_id,
          :performer_id,
          :starts_on,
          :ends_on,
          :revision,
          :currency,
          :total_minor,
          :inserted_at
        ])
    )
  end

  defp query(member, :deliveries, branch, status) do
    branches = branches(member, branch)

    from(d in Delivery,
      join: r in Rule,
      on: d.rule_id == r.id,
      join: e in Event,
      on: d.event_id == e.id,
      join: b in Booking,
      on: b.id == coalesce(e.related_booking_id, e.booking_id),
      where: r.organization_id == ^member.organization_id and b.branch_id in subquery(branches),
      select: %{
        id: d.id,
        booking_id: b.id,
        event: r.event,
        channel: r.channel,
        status: d.status,
        due_at: d.due_at,
        updated_at: d.updated_at,
        recipient:
          fragment(
            "CASE WHEN ? THEN ? ELSE NULL END",
            ^Access.contacts?(member),
            d.email_recipient
          )
      }
    )
    |> with_status(status)
  end

  defp query(member, :audit, _, _) do
    from(a in Audit,
      where: a.organization_id == ^member.organization_id,
      select: map(a, [:id, :actor_id, :action, :subject_id, :inserted_at])
    )
  end

  defp query(member, :exchange, branch, status) do
    branches = branches(member, branch)

    query =
      from(f in DataExchange,
        where:
          f.organization_id == ^member.organization_id and f.actor_id == ^member.account_id and
            f.branch_id in subquery(branches),
        select: map(f, [:id, :branch_id, :kind, :operation, :inserted_at])
      )

    query = if Access.contacts?(member), do: query, else: where(query, [f], f.kind != :customers)
    if status, do: where(query, [f], f.operation == ^status), else: query
  end

  defp query(member, :waitlist, branch, status) do
    branches = branches(member, branch)

    query =
      from(e in Entry,
        where: e.organization_id == ^member.organization_id and e.branch_id in subquery(branches),
        select:
          map(e, [
            :id,
            :branch_id,
            :service_id,
            :customer_id,
            :performer_id,
            :from_date,
            :to_date,
            :closed_at
          ])
      )

    case status do
      :closed -> where(query, [e], not is_nil(e.closed_at))
      :open -> where(query, [e], is_nil(e.closed_at))
      nil -> query
    end
  end

  defp branches(member, nil), do: from(b in Access.branches(member), select: b.id)

  defp branches(_, branch),
    do: from(b in Ritmica.Organizations.Branch, where: b.id == ^branch, select: b.id)

  defp with_status(query, nil), do: query
  defp with_status(query, status), do: where(query, [r], r.status == ^status)

  defp booking_ids(member, branch), do: member |> Journal.scoped_bookings() |> in_branch(branch)

  defp customer_ids(member, branch),
    do: member |> Customers.scoped_customers() |> in_branch(branch)

  defp in_branch(query, nil), do: select(query, [r], r.id)
  defp in_branch(query, branch), do: from(r in query, where: r.branch_id == ^branch, select: r.id)
end

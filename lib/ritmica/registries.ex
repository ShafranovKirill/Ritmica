defmodule Ritmica.Registries do
  @moduledoc "Bounded staff lists for financial and access records without a public projection."
  import Ecto.Query

  alias Ritmica.{Access, Payroll, Repo}
  alias Ritmica.Identity.Invitation
  alias Ritmica.Registries.{Finance, Growth, Operations}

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
    limit = Map.get(opts, :limit, Ritmica.ListPage.size())
    cursor = Map.get(opts, :after_id, 0)
    direction = Map.get(opts, :direction, :asc)
    branch = Map.get(opts, :branch_id)
    status = Map.get(opts, :status)
    record = Map.get(opts, :id)
    customer = Map.get(opts, :customer_id)
    from = Map.get(opts, :from)
    until = Map.get(opts, :until)

    with true <-
           Map.keys(opts) --
             [
               :direction,
               :limit,
               :after_id,
               :branch_id,
               :status,
               :id,
               :customer_id,
               :from,
               :until
             ] == [],
         true <- direction in [:asc, :desc],
         true <- is_integer(limit) and limit in 1..100,
         true <- is_integer(cursor) and cursor in 0..@max_id,
         true <- is_nil(branch) or (is_integer(branch) and branch in 1..@max_id),
         true <- is_nil(record) or (is_integer(record) and record in 1..@max_id),
         true <-
           is_nil(customer) or
             (kind in [:passes, :certificates] and is_integer(customer) and customer in 1..@max_id),
         true <- valid_period?(kind, from, until),
         :ok <- validate_status(kind, status),
         :ok <- supports_branch(kind, branch) do
      scoped(actor, org, kind, fn member ->
        with :ok <- authorize(member, kind),
             :ok <- validate_branch(member, branch) do
          base = query(member, kind, branch, status)

          query =
            cursor_query(base, cursor, direction)
            |> filter_opt(record, :id, :equal)
            |> filter_opt(customer, :customer_id, :equal)
            |> filter_opt(from, :inserted_at, :from)
            |> filter_opt(until, :inserted_at, :until)

          results =
            Repo.all(from(r in query, order_by: [{^direction, r.id}], limit: ^(limit + 1)))

          %{rows: entries, next: next} = Ritmica.ListPage.split(results, limit)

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

  defp cursor_query(query, 0, _), do: query
  defp cursor_query(query, cursor, :asc), do: where(query, [r], r.id > ^cursor)
  defp cursor_query(query, cursor, :desc), do: where(query, [r], r.id < ^cursor)

  defp valid_period?(_, nil, nil), do: true

  defp valid_period?(kind, from, until) when kind in [:payments, :receipts] do
    (is_nil(from) or match?(%DateTime{}, from)) and
      (is_nil(until) or match?(%DateTime{}, until)) and
      (is_nil(from) or is_nil(until) or DateTime.compare(from, until) == :lt)
  end

  defp valid_period?(_, _, _), do: false

  defp filter_opt(query, nil, _, _), do: query
  defp filter_opt(query, value, field, :equal), do: where(query, [r], field(r, ^field) == ^value)
  defp filter_opt(query, value, field, :from), do: where(query, [r], field(r, ^field) >= ^value)
  defp filter_opt(query, value, field, :until), do: where(query, [r], field(r, ^field) < ^value)

  defp scoped(actor, org, kind, fun) when is_map_key(@optional, kind),
    do:
      Access.run_in_block(actor, org, registry_permission(kind), Map.fetch!(@optional, kind), fun)

  defp scoped(actor, org, kind, fun), do: Access.run(actor, org, registry_permission(kind), fun)

  defp registry_permission(kind) when kind in [:payments, :receipts, :passes, :certificates],
    do: :finance

  defp registry_permission(:deliveries), do: :notifications
  defp registry_permission(kind) when kind in [:segments, :campaigns], do: :crm
  defp registry_permission(kind) when kind in [:waitlist, :exchange], do: kind
  defp registry_permission(_), do: :manage

  defp authorize(%{role: :owner}, _), do: :ok

  defp authorize(%{role: :admin}, kind)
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

  defp validate_status(kind, status)
       when kind in [:passes, :certificates] and status in [:available, :depleted, :expired],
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

  defp query(member, kind, branch, status)
       when kind in [:payments, :receipts, :passes, :certificates],
       do: Finance.query(member, kind, branch, status)

  defp query(member, kind, branch, status) when kind in [:segments, :campaigns, :advertising],
    do: Growth.query(member, kind, branch, status)

  defp query(member, :payroll, branch, _) do
    branches = branch_ids(member, branch)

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

  defp query(member, kind, branch, status)
       when kind in [:deliveries, :audit, :exchange, :waitlist],
       do: Operations.query(member, kind, branch, status)

  def branch_ids(member, nil), do: from(b in Access.branches(member), select: b.id)

  def branch_ids(_, branch),
    do:
      from(b in subquery(Ritmica.Organizations.Directory.branch_directory()),
        where: b.id == ^branch,
        select: b.id
      )
end

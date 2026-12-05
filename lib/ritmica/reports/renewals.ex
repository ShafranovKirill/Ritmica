defmodule Ritmica.Reports.Renewals do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Repo, Reports}
  alias Ritmica.Customers.Customer
  alias Ritmica.Organizations.Organization
  alias Ritmica.Payments.{Pass, PassRenewals}
  alias Ritmica.Reports.Analytics

  def read(
        %{role: :owner, organization_id: org},
        branches,
        days,
        %{show_renewals: true} = filters
      ) do
    {left, right} = Reports.bounds(days, %{time_zone: "Etc/UTC"})
    tracking = Repo.get!(Organization, org).renewal_tracking_since
    now = DateTime.utc_now()
    mature_at = DateTime.add(now, -PassRenewals.window_days(), :day)
    branch_ids = Enum.map(branches, & &1.id)

    next_sales =
      from(n in PassRenewals.paid(Pass),
        join: c in Customer,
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

    sales =
      from(p in PassRenewals.paid(Pass),
        join: c in Customer,
        on: c.id == p.customer_id and c.organization_id == p.organization_id,
        where:
          p.organization_id == ^org and c.branch_id in ^branch_ids and
            not is_nil(p.service_id) and p.expires_at > ^left and
            p.expires_at <= ^right and p.expires_at <= ^now,
        left_join: n in subquery(next_sales),
        on: n.previous == p.id,
        select: %{
          id: p.id,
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

    buckets =
      Repo.all(
        from(p in subquery(sales),
          group_by: [p.tracked, p.mature],
          select: {p.tracked, p.mature, count(), count(p.next_id)}
        )
      )

    summary =
      Enum.reduce(buckets, %{expired: 0, mature: 0, renewed: 0, waiting: 0, uncovered: 0}, fn
        {true, true, n, renewed}, acc ->
          %{acc | expired: acc.expired + n, mature: n, renewed: renewed}

        {true, false, n, _}, acc ->
          %{acc | expired: acc.expired + n, waiting: n}

        {false, _, n, _}, acc ->
          %{acc | expired: acc.expired + n, uncovered: acc.uncovered + n}
      end)

    {:ok,
     %{
       summary: summary,
       tracking: tracking,
       detail: if(filters[:detail] == :renewals, do: details(sales, filters[:cursor]))
     }}
  end

  def read(_, _, _, %{detail: :renewals}), do: {:error, :forbidden}
  def read(_, _, _, _), do: {:ok, nil}

  defp details(sales, cursor) do
    query =
      from(p in subquery(sales), order_by: [p.expires_at, p.id], limit: ^Analytics.page_limit())

    query =
      case cursor do
        {at, id} ->
          from(p in query, where: p.expires_at > ^at or (p.expires_at == ^at and p.id > ^id))

        _ ->
          query
      end

    {rows, next} = query |> Repo.all() |> Analytics.page(&{&1.expires_at, &1.id})
    %{rows: rows, next: next}
  end
end

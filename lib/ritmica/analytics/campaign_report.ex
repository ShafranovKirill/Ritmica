defmodule Ritmica.Analytics.CampaignReport do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Analytics.Facts.{Attribution, Cost}

  @page_size 250

  # Costs can exist without visits and untagged visits have no Direct cost.
  # Recompute each bucket from source facts, never from previously emitted totals.
  def rows(connection, roots, days) do
    costs =
      from(c in Cost,
        where:
          c.connection_id == ^connection.id and c.organization_id == ^connection.organization_id and
            c.day >= ^days.first and c.day <= ^days.last,
        group_by: c.campaign_ref,
        select: %{ref: c.campaign_ref, spend: sum(c.amount_minor)}
      )

    acquired =
      from(a in subquery(roots),
        group_by: a.campaign_ref,
        select: %{ref: a.campaign_ref, confirmed: count(a.booking_id, :distinct)}
      )

    totals =
      from(c in subquery(costs),
        full_join: a in subquery(acquired),
        on: c.ref == a.ref,
        select: %{
          ref: coalesce(c.ref, a.ref),
          confirmed: coalesce(a.confirmed, 0),
          spend: c.spend
        }
      )

    ordered =
      from(t in subquery(totals), order_by: [asc_nulls_last: t.ref], limit: ^(@page_size + 1))

    Stream.unfold(:first, fn
      :done ->
        nil

      cursor ->
        {page, more} = ordered |> after_ref(cursor) |> Repo.all() |> Enum.split(@page_size)
        next = if more == [], do: :done, else: List.last(page).ref
        {batch(connection, roots, page), next}
    end)
    |> Enum.concat()
  end

  defp after_ref(query, :first), do: query
  defp after_ref(query, cursor), do: where(query, [t], t.ref > ^cursor or is_nil(t.ref))

  defp batch(_, _, []), do: []

  defp batch(connection, roots, page) do
    ids = for %{ref: ref} <- page, not is_nil(ref), do: ref
    untagged = length(ids) < length(page)

    cohort =
      from(r in subquery(roots),
        where: r.campaign_ref in ^ids or (^untagged and is_nil(r.campaign_ref))
      )

    bookings =
      from(a in Attribution,
        join: root in subquery(cohort),
        on: a.origin_booking_id == root.booking_id,
        join: b in subquery(Ritmica.VisitFacts.campaign_visits(connection.organization_id)),
        on: b.id == a.booking_id and b.organization_id == a.organization_id,
        where:
          a.connection_id == ^connection.id and a.organization_id == ^connection.organization_id
      )

    attended =
      Repo.all(
        from([_, root, b] in bookings,
          where: b.status == :completed,
          group_by: root.campaign_ref,
          select: {root.campaign_ref, count(b.id, :distinct)}
        )
      )
      |> Map.new()

    revenue_by_ref =
      Ritmica.Payments.Revenue.grouped_visits(
        from([_, root, b] in bookings,
          distinct: true,
          select: %{id: b.id, bucket: root.campaign_ref}
        )
      )

    names =
      Repo.all(
        from(c in Cost,
          where:
            c.organization_id == ^connection.organization_id and c.connection_id == ^connection.id and
              c.campaign_ref in ^ids,
          distinct: c.campaign_ref,
          order_by: [asc: c.campaign_ref, desc: c.day],
          select: {c.campaign_ref, c.campaign_name}
        )
      )
      |> Map.new()

    for %{ref: campaign, confirmed: count, spend: amount} <- page do
      revenue = Map.get(revenue_by_ref, campaign, %{})
      spend = amount && Ritmica.Payments.Revenue.minor_integer(amount)
      net = get_in(revenue, [connection.currency, :net_minor]) || 0

      %{
        campaign_id: campaign,
        campaign_name: Map.get(names, campaign),
        confirmed: count,
        attended: Map.get(attended, campaign, 0),
        spend_minor: spend,
        revenue: revenue,
        cpa_minor: spend && Ritmica.ReportMetrics.ratio(spend, count),
        roas: spend && Ritmica.ReportMetrics.ratio(net, spend)
      }
    end
  end
end

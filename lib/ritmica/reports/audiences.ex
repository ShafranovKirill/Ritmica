defmodule Ritmica.Reports.Audiences do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Customers, Repo, Reports}
  alias Ritmica.Reports.Analytics
  alias Ritmica.Scheduling.{Booking, Calendar}

  def read(member, branches, days, filters) do
    org = member.organization_id

    eligible =
      Reports.attended(
        from(b in Booking, where: b.organization_id == ^org and not is_nil(b.customer_id))
      )

    prior =
      Enum.reduce(branches, dynamic(false), fn branch, ranges ->
        {left, _} = Calendar.bounds(days.first, branch)
        dynamic([b], ^ranges or (b.branch_id == ^branch.id and b.starts_at < ^left))
      end)

    current =
      from(b in Analytics.bounded(branches, days, Booking),
        where: b.organization_id == ^org and not is_nil(b.customer_id)
      )

    cohort =
      from(b in Reports.attended(current),
        group_by: b.customer_id,
        select: %{customer_id: b.customer_id, visits: count(), starts_at: min(b.starts_at)}
      )

    ids = from(c in subquery(cohort), select: c.customer_id)
    history = from(b in eligible, where: ^prior)

    returning =
      from(b in history, where: b.customer_id == parent_as(:customer_cohort).customer_id)

    known_history =
      from(b in history, where: b.customer_id in subquery(ids), select: min(b.starts_at))

    classified =
      from(c in subquery(cohort),
        as: :customer_cohort,
        select: %{
          customer_id: c.customer_id,
          visits: c.visits,
          starts_at: c.starts_at,
          returning: exists(subquery(returning))
        }
      )

    totals =
      Repo.all(
        from(c in subquery(classified),
          group_by: c.returning,
          select: {c.returning, count(), sum(c.visits)}
        )
      )
      |> Map.new(fn {returning, n, visits} ->
        {returning, %{customers: n, visits: Reports.minor_integer(visits)}}
      end)

    %{
      new: Map.get(totals, false, %{customers: 0, visits: 0}),
      returning: Map.get(totals, true, %{customers: 0, visits: 0}),
      history_since: Repo.one(known_history),
      detail: if(filters[:detail] == :audience, do: details(classified, member, filters[:cursor]))
    }
  end

  defp details(classified, member, cursor) do
    people = Customers.scoped_customers(member)

    rows =
      from(c in subquery(classified),
        join: p in subquery(people),
        on: p.id == c.customer_id,
        order_by: [c.starts_at, c.customer_id],
        limit: ^Analytics.page_limit(),
        select: %{
          id: p.id,
          name: p.name,
          branch_id: p.branch_id,
          starts_at: c.starts_at,
          visits: c.visits,
          returning: c.returning
        }
      )
      |> after_cursor(cursor)
      |> Repo.all()

    {rows, next} = Analytics.page(rows, &{&1.starts_at, &1.id})
    %{rows: rows, next: next}
  end

  defp after_cursor(query, {at, id}),
    do: from(c in query, where: c.starts_at > ^at or (c.starts_at == ^at and c.customer_id > ^id))

  defp after_cursor(query, _), do: query
end

defmodule Ritmica.CRM.Lifecycle do
  @moduledoc "Current status across visible cards of the same person. No persisted counters."
  import Ecto.Query
  alias Ritmica.{Customers, Repo, VisitFacts}
  require VisitFacts

  def facts(member, now, branch \\ nil) do
    cards = Customers.scoped_customers(member) |> select([c], %{id: c.id, person_id: c.person_id})
    bookings = VisitFacts.counted(VisitFacts.scoped_bookings(member))

    from(b in bookings,
      join: c in subquery(cards),
      as: :card,
      on: c.id == b.customer_id,
      where: b.status != :cancelled,
      group_by: c.person_id,
      select: %{
        person: c.person_id,
        bookings: count(b.id),
        visits: filter(count(b.id), VisitFacts.credited(b, ^now)),
        last: filter(max(b.ends_at), VisitFacts.credited(b, ^now)),
        upcoming: filter(min(b.starts_at), b.ends_at > ^now and b.status == :confirmed)
      }
    )
    |> in_branch(branch)
  end

  defp in_branch(query, nil), do: query
  defp in_branch(query, branch), do: where(query, [b], b.branch_id == ^branch)

  def query(member, now, ids \\ nil) do
    # Limit aggregation to the page and its accessible sibling cards.
    scoped_facts = facts(member, now)

    scoped_facts =
      if ids do
        persons =
          from(c in Customers.scoped_customers(member), where: c.id in ^ids, select: c.person_id)

        where(scoped_facts, [card: card], card.person_id in subquery(persons))
      else
        scoped_facts
      end

    from(c in Customers.scoped_customers(member),
      left_join: f in subquery(scoped_facts),
      on: f.person == c.person_id,
      select: %{
        id: c.id,
        visits: coalesce(f.visits, 0),
        last: f.last,
        upcoming: f.upcoming,
        status:
          type(
            fragment(
              """
              CASE WHEN coalesce(?,0) = 0 THEN CASE WHEN ? IS NULL THEN 'new' ELSE 'booked' END
                   WHEN ? IS NULL AND ? < ? THEN 'lost'
                   WHEN ? IS NULL AND ? < ? THEN 'sleeping'
                   WHEN ? >= 5 THEN 'regular'
                   WHEN ? >= 2 THEN 'repeat'
                   ELSE 'first' END
              """,
              f.visits,
              f.upcoming,
              f.upcoming,
              f.last,
              ^DateTime.add(now, -90, :day),
              f.upcoming,
              f.last,
              ^DateTime.add(now, -30, :day),
              f.visits,
              f.visits
            ),
            :string
          )
      }
    )
  end

  def filter_status(query, member, status) do
    ids =
      from(s in subquery(query(member, DateTime.utc_now())),
        where: s.status == ^status,
        select: s.id
      )

    where(query, [c], c.id in subquery(ids))
  end

  def lookup(_, []), do: %{}

  def lookup(member, ids) do
    from(s in query(member, DateTime.utc_now(), ids), where: s.id in ^ids)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  def decorate(member, rows) do
    by_id = lookup(member, Enum.map(rows, & &1.id))
    Enum.map(rows, &Map.put(&1, :lifecycle, by_id[&1.id]))
  end

  def page(page, member), do: %{page | rows: decorate(member, page.rows)}
end

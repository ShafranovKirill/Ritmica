defmodule Ritmica.Campaigns.Outcomes do
  @moduledoc "Observed after the last confirmed delivery, including across visible cards. No causal inference."
  import Ecto.Query
  alias Ritmica.{Blocks, Customers, Payments, Permissions, Repo, VisitFacts}
  alias Ritmica.Campaigns.Recipient

  def measure(member, id) do
    cards = Customers.scoped_customers(member)

    deliveries =
      from(r in Recipient,
        join: c in subquery(cards),
        on: c.id == r.customer_id,
        where: r.organization_id == ^member.organization_id and r.status == :delivered,
        select: %{id: r.id, person: c.person_id, campaign: r.campaign_id, at: r.updated_at}
      )

    visits =
      from(b in VisitFacts.attended(VisitFacts.scoped_bookings(member)),
        join: c in subquery(cards),
        on: c.id == b.customer_id,
        select: %{
          id: b.id,
          person: c.person_id,
          starts_at: b.starts_at,
          inserted_at: b.inserted_at,
          ends_at: b.ends_at
        }
      )

    attributed =
      from(v in subquery(visits),
        as: :outcome,
        join: d in subquery(deliveries),
        as: :delivery,
        on: d.person == v.person,
        where:
          d.campaign == ^id and v.inserted_at > d.at and v.starts_at > d.at and
            v.ends_at <= datetime_add(d.at, 14, "day"),
        where:
          not exists(
            from(later in subquery(deliveries),
              where:
                later.person == parent_as(:outcome).person and
                  later.at < parent_as(:outcome).inserted_at and
                  (later.at > parent_as(:delivery).at or
                     (later.at == parent_as(:delivery).at and later.id > parent_as(:delivery).id))
            )
          )
      )

    rows =
      Repo.all(from([v, d] in attributed, select: {v.id, d.id, v.person}))
      |> Ritmica.Campaigns.Relations.rows(
        :attributed_visits,
        {:campaign, id},
        :booking,
        &elem(&1, 0)
      )

    returning =
      Repo.one(
        from([v, d] in attributed,
          where:
            exists(
              from(prior in subquery(visits),
                where:
                  prior.person == parent_as(:outcome).person and
                    prior.ends_at <= parent_as(:delivery).at
              )
            ),
          select: count(v.person, :distinct)
        )
      )

    amount =
      if Permissions.available?(member, :finance) and
           Blocks.enabled?(member.organization_id, :payments) do
        Payments.Revenue.revenue(from(v in attributed, select: v.id))
      end

    %{
      returning: returning,
      visitors: MapSet.size(MapSet.new(rows, &elem(&1, 2))),
      visits: length(rows),
      revenue: amount,
      by_recipient: Enum.frequencies_by(rows, &elem(&1, 1))
    }
  end
end

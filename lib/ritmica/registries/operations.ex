defmodule Ritmica.Registries.Operations do
  @moduledoc false

  import Ecto.Query

  alias Ritmica.{Access, Audit, DataExchange, Registries}
  alias Ritmica.Notifications.{Delivery, Rule}
  alias Ritmica.Scheduling.{Booking, Event}
  alias Ritmica.Waitlist.Entry

  def query(member, :deliveries, branch, status) do
    branches = Registries.branch_ids(member, branch)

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

  def query(member, :audit, _, _) do
    from(a in Audit,
      where: a.organization_id == ^member.organization_id,
      select: map(a, [:id, :actor_id, :action, :subject_id, :inserted_at])
    )
  end

  def query(member, :exchange, branch, status) do
    branches = Registries.branch_ids(member, branch)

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

  def query(member, :waitlist, branch, status) do
    branches = Registries.branch_ids(member, branch)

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

  defp with_status(query, nil), do: query
  defp with_status(query, status), do: where(query, [r], r.status == ^status)
end

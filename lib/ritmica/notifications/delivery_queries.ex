defmodule Ritmica.Notifications.DeliveryQueries do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Repo}
  alias Ritmica.Identity.Membership
  alias Ritmica.Notifications.{Delivery, Rule}
  alias Ritmica.Scheduling.{Booking, Event}
  import Ritmica.Notifications.Policy, only: [manage: 3]

  def list_deliveries(actor, org), do: deliveries(actor, org, %{}, :records)
  def delivery_overview(actor, org, filters), do: deliveries(actor, org, filters, :overview)

  defp deliveries(actor, org, filters, projection) do
    manage(actor, org, fn ->
      membership = Repo.get_by!(Membership, account_id: actor, organization_id: org)

      limit = Map.get(filters, :limit, 100)
      show_recipient? = Access.contacts?(membership)

      query =
        from(d in Delivery,
          join: r in Rule,
          on: d.rule_id == r.id,
          join: e in Event,
          on: d.event_id == e.id,
          join: b in Booking,
          on: b.id == fragment("COALESCE(?, ?)", e.related_booking_id, e.booking_id),
          where: r.organization_id == ^org,
          order_by: [desc: d.id],
          limit: ^limit
        )

      query =
        if membership.role == :owner do
          query
        else
          branches = Access.branches(membership) |> select([b], b.id)
          where(query, [d, r, e, b], b.branch_id in subquery(branches))
        end

      query =
        Enum.reduce(Map.delete(filters, :limit), query, fn
          {:branch, id}, q -> where(q, [d, r, e, b], b.branch_id == ^id)
          {:event, event}, q -> where(q, [d, r], r.event == ^event)
          {:channel, channel}, q -> where(q, [d, r], r.channel == ^channel)
          {:status, status}, q -> where(q, [d], d.status == ^status)
          {:before, id}, q -> where(q, [d], d.id < ^id)
          {:id, id}, q -> where(q, [d], d.id == ^id)
          {:from, from}, q -> where(q, [d], d.inserted_at >= ^from)
          {:until, until}, q -> where(q, [d], d.inserted_at < ^until)
        end)

      case projection do
        :records ->
          {:ok, Repo.all(query)}

        :overview ->
          {:ok,
           Repo.all(
             from([d, r, e, b] in query,
               select: %{
                 id: d.id,
                 booking_id: b.id,
                 event: r.event,
                 channel: r.channel,
                 status: d.status,
                 date: d.inserted_at,
                 reason: d.email_result,
                 recipient:
                   fragment(
                     "CASE WHEN ? THEN COALESCE(?, ?) END",
                     ^show_recipient?,
                     d.recipient_hint,
                     d.email_recipient
                   )
               }
             )
           )}
      end
    end)
  end
end

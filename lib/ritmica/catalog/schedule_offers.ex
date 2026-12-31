defmodule Ritmica.Catalog.ScheduleOffers do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.Repo
  alias Ritmica.Catalog.{AssignmentRead, Offering, Performer, Service}

  def for_service(branch, service_id, performer, scope, lock? \\ false) do
    query = offers(branch, service_id, performer, scope)

    if lock? do
      Repo.all(from([o, s, _p] in query, lock: fragment("FOR SHARE OF ?, ?", o, s)))
    else
      Repo.all(query)
    end
    |> Enum.map(&payment_terms/1)
  end

  defp payment_terms(row) do
    {modes, offer} = Map.pop(row, :payment_modes)
    online_only = "online" in (modes || []) and "onsite" not in modes
    %{offer | prepayment_required: offer.prepayment_required || online_only}
  end

  def for_week(branch, service_id, performer, scope) do
    query = offers(branch, service_id, performer, scope)

    from([_, s] in query,
      select_merge: %{booking_policy: fragment("to_jsonb(?) -> 'booking_policy'", s)}
    )
    |> Repo.all()
    |> Enum.map(fn row ->
      {payment_terms(Map.delete(row, :booking_policy)), Service.effective_policy(branch, row)}
    end)
  end

  defp offers(branch, service_id, performer, scope) do
    query =
      from(o in Offering,
        as: :offering,
        where: ^AssignmentRead.available(:offering),
        join: s in Service,
        on: s.id == o.service_id and s.organization_id == o.organization_id,
        join: p in Performer,
        on: p.id == o.performer_id and p.organization_id == o.organization_id,
        where:
          o.organization_id == ^branch.organization_id and o.branch_id == ^branch.id and
            is_nil(p.dismissed_at) and not p.dismissed and not p.archived,
        order_by: o.performer_id,
        select: %{
          performer_id: o.performer_id,
          performer_name: p.name,
          service_id: s.id,
          service_name: s.name,
          category_id: s.category_id,
          service_type: s.service_type,
          unified: s.unified,
          price_ceiling_minor:
            fragment("CASE WHEN ? THEN ? ELSE NULL END", o.inherits_price, s.price_max_minor),
          duration_minutes: coalesce(o.duration_minutes, s.duration_minutes),
          buffer_before_minutes: s.buffer_before_minutes,
          buffer_after_minutes: s.buffer_after_minutes,
          prepayment_required: s.prepayment_required,
          payment_modes: fragment("to_jsonb(?) -> 'payment_modes'", s),
          currency: o.currency,
          price_minor: o.price_minor
        }
      )

    query =
      case service_id do
        nil -> query
        ids when is_list(ids) -> where(query, [o], o.service_id in ^ids)
        id -> where(query, [o], o.service_id == ^id)
      end

    query =
      if performer == :any,
        do: query,
        else: from([o, _, _] in query, where: o.performer_id == ^performer)

    restrict(query, scope)
  end

  defp restrict(query, :classic),
    do:
      from([o, s, p] in query,
        where: o.public and s.booking_visible and p.booking_visible and s.service_type != "group"
      )

  defp restrict(query, scope) when scope in [:guest, :public],
    do: from([o, s, p] in query, where: o.public and s.booking_visible and p.booking_visible)

  defp restrict(query, {:customer, _}),
    do: from([o, s, p] in query, where: o.public and s.booking_visible and p.booking_visible)

  defp restrict(query, %Ritmica.Access{} = member) do
    if Ritmica.Permissions.own_only?(member),
      do:
        from([_, _, p] in query,
          where:
            p.id in subquery(
              select(Ritmica.Catalog.ScheduleStaff.performers(member), [person], person.id)
            )
        ),
      else: query
  end

  defp restrict(query, _), do: query
end

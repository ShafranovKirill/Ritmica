defmodule Ritmica.Scheduling.Offers do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.Repo
  alias Ritmica.Catalog.{Assignments, Offering, Performer, Service}
  alias Ritmica.Identity.Membership

  def for_service(branch, service_id, performer, scope, lock? \\ false) do
    query =
      from(o in Offering,
        as: :offering,
        where: ^Assignments.available(:offering),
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
          duration_minutes: coalesce(o.duration_minutes, s.duration_minutes),
          buffer_before_minutes: s.buffer_before_minutes,
          buffer_after_minutes: s.buffer_after_minutes,
          currency: o.currency,
          price_minor: o.price_minor
        }
      )

    query =
      if is_nil(service_id), do: query, else: where(query, [o], o.service_id == ^service_id)

    query =
      if performer == :any,
        do: query,
        else: from([o, _, _] in query, where: o.performer_id == ^performer)

    query = restrict(query, scope)

    if lock? do
      Repo.all(from([o, s, _p] in query, lock: fragment("FOR SHARE OF ?, ?", o, s)))
    else
      Repo.all(query)
    end
  end

  defp restrict(query, :classic) do
    from([o] in query,
      where:
        o.public and
          (o.price_minor == 0 or
             not exists(
               from(policy in Ritmica.Payments.Policy,
                 where:
                   policy.organization_id == parent_as(:offering).organization_id and
                     policy.service_id == parent_as(:offering).service_id
               )
             ))
    )
  end

  defp restrict(query, scope) when scope in [:guest, :public],
    do: from([o] in query, where: o.public)

  defp restrict(query, {:customer, _}),
    do: from([o] in query, where: o.public)

  defp restrict(query, %Membership{role: :performer, account_id: account_id}),
    do: from([_, _, p] in query, where: p.account_id == ^account_id)

  defp restrict(query, _), do: query
end

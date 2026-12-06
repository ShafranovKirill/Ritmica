defmodule Ritmica.Payments.PassRenewals do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Customers, Repo}
  alias Ritmica.Payments.{Attempt, Pass, Refund}

  @days 30
  def window_days, do: @days

  def options(actor, org, branch, customer, service) when is_integer(service) do
    Access.run_in_block(actor, org, :finance, :passes_and_gift_cards, fn member ->
      with true <- member.role in [:owner, :admin],
           {:ok, _} <- Access.branch(member, branch),
           {:ok, %{branch_id: ^branch}} <- Customers.scoped_customer(member, customer) do
        {:ok,
         Repo.all(
           from(p in available(org, customer, service),
             order_by: [desc: p.expires_at, desc: p.id]
           )
         )}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  def options(_, _, _, _, _), do: {:ok, []}

  def validate(org, customer, %{"service_id" => service, "renewed_from_id" => id}) do
    if is_integer(service) and
         Repo.exists?(from(p in available(org, customer, service), where: p.id == ^id)),
       do: :ok,
       else: {:error, :invalid_renewal}
  end

  def validate(_, _, _), do: :ok

  def confirmed_link(org, customer, %{"service_id" => service, "renewed_from_id" => id}) do
    # A delayed payment still purchases the package. It qualifies as a renewal
    # only if the predecessor and the observation window still qualify.
    query = candidates(org, customer, service)
    if Repo.exists?(from(p in query, where: p.id == ^id)), do: id
  end

  def confirmed_link(_, _, _), do: nil

  def paid(query) do
    from(p in query,
      as: :paid_pass,
      join: a in Attempt,
      on: a.id == p.attempt_id and a.organization_id == p.organization_id,
      where:
        a.status == :succeeded and is_nil(a.released_at) and
          not exists(
            from(r in Refund,
              where:
                r.attempt_id == parent_as(:paid_pass).attempt_id and
                  r.organization_id == parent_as(:paid_pass).organization_id and
                  r.status == :succeeded
            )
          )
    )
  end

  defp available(org, customer, service) do
    from(p in candidates(org, customer, service),
      where:
        not exists(
          from(a in Attempt,
            where:
              a.organization_id == ^org and a.customer_id == ^customer and a.kind == :package and
                a.status in [:pending, :review] and is_nil(a.released_at) and
                fragment(
                  "?->>'renewed_from_id' = ?::text",
                  a.package_terms,
                  parent_as(:paid_pass).id
                )
          )
        )
    )
  end

  defp candidates(org, customer, service) do
    now = DateTime.utc_now()
    cutoff = DateTime.add(now, -@days, :day)

    linked =
      from(n in paid(Pass),
        where:
          n.organization_id == ^org and n.customer_id == ^customer and
            not is_nil(n.renewed_from_id),
        select: %{previous: n.renewed_from_id}
      )

    from(p in paid(Pass),
      where:
        p.organization_id == ^org and p.customer_id == ^customer and p.service_id == ^service and
          p.expires_at <= ^now and p.expires_at >= ^cutoff and
          not exists(from(n in subquery(linked), where: n.previous == parent_as(:paid_pass).id))
    )
  end
end

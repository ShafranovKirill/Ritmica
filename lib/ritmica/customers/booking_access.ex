defmodule Ritmica.Customers.BookingAccess do
  @moduledoc "Lock an explicitly linked customer card for an authenticated account."
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Customers.Customer

  def customer({:customer, account_id}, organization_id, id)
      when is_integer(account_id) and is_integer(id) do
    Access.found(
      Repo.one(
        from(c in linked(account_id, organization_id), where: c.id == ^id, lock: "FOR SHARE")
      )
    )
  end

  def customer(_, _, _), do: {:error, :not_found}

  def lock_linked({:customer, account_id}, organization_id, ids) when is_integer(account_id) do
    Repo.all(
      from(c in linked(account_id, organization_id),
        where: c.id in ^ids,
        order_by: c.id,
        select: c.id,
        lock: "FOR SHARE"
      )
    )
  end

  defp linked(account_id, organization_id) do
    from(c in Customer,
      where:
        c.organization_id == ^organization_id and
          c.person_id in subquery(
            from(root in Customer,
              where: root.organization_id == ^organization_id and root.account_id == ^account_id,
              select: root.id
            )
          )
    )
  end
end

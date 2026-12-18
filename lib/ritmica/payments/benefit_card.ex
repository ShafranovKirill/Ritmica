defmodule Ritmica.Payments.BenefitCard do
  @moduledoc "Read an issued product through its customer's accessible branch."
  import Ecto.Query
  alias Ritmica.{Access, Customers, Payments, Permissions, Repo}

  def get(actor, org, branch, type, id) do
    Payments.Transaction.read(actor, org, :passes_and_gift_cards, fn member ->
      with {:ok, %{branch_id: ^branch} = row} <- scoped(member, type, id) do
        {:ok,
         %{
           type => row.product,
           selling_branch_id: branch,
           customer_name: row.name,
           author: row.author
         }}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  def scoped(member, type, id) when type in [:pass, :certificate] and is_integer(id) do
    if member.role in [:owner, :admin] && Permissions.available?(member, :finance) do
      schema = if type == :pass, do: Payments.Pass, else: Payments.Certificate

      query =
        from(p in schema,
          join: c in subquery(Customers.scoped_customers(member)),
          on: p.customer_id == c.id and p.organization_id == c.organization_id,
          left_join: a in Ritmica.Payments.Directory.Author,
          on: a.id == p.actor_id,
          where: p.organization_id == ^member.organization_id and p.id == ^id,
          select: %{product: p, branch_id: c.branch_id, name: c.name, author: a.name}
        )

      query =
        if type == :certificate,
          do: where(query, [p, c], p.account_branch_id == c.branch_id),
          else: query

      Access.found(Repo.one(query))
    else
      {:error, :forbidden}
    end
  end

  def note_target(member, type, id) do
    with {:ok, row} <- scoped(member, type, id), do: {:ok, %{id: row.product.id}}
  end
end

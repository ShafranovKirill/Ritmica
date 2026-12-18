defmodule Ritmica.Scheduling.Scope do
  @moduledoc """
  Staff scope comes from current membership. A client scope takes an authenticated
  account ID from the server entry point and resolves explicitly linked cards only.
  """
  import Ecto.Query

  alias Ritmica.{Access, Repo}
  defdelegate lock_performers(org, ids, mode, opts \\ []), to: Ritmica.Catalog
  alias Ritmica.Customers.Customer
  alias Ritmica.Identity.Membership
  defdelegate public_organization(slug), to: Ritmica.Organizations.Directory
  defdelegate allow_public(org), to: Ritmica.Organizations.Directory

  defdelegate branch(scope, org, id, mode \\ :read, opts \\ []),
    to: Ritmica.Organizations.Directory,
    as: :schedule_branch

  defdelegate with_schedule_mode(query), to: Ritmica.Organizations.Directory

  def performer_allowed?(%Membership{} = member, id) do
    not Ritmica.Permissions.own_only?(member) or
      Repo.exists?(from(p in performers(member), where: p.id == ^id))
  end

  def performer_allowed?(_, _), do: true

  defdelegate performers(member), to: Ritmica.Catalog, as: :visible_performers

  def assigned?(branch, performer_id) do
    Ritmica.Catalog.assigned?(
      branch.organization_id,
      :performer,
      performer_id,
      branch.id
    )
  end

  def customer({:customer, account_id}, organization_id, id)
      when is_integer(account_id) and is_integer(id) do
    Access.found(
      Repo.one(
        from(c in Customer,
          where:
            c.id == ^id and c.organization_id == ^organization_id and
              c.person_id in subquery(
                from(root in Customer,
                  where:
                    root.organization_id == ^organization_id and root.account_id == ^account_id,
                  select: root.id
                )
              ),
          lock: "FOR SHARE"
        )
      )
    )
  end

  def customer(_, _, _), do: {:error, :not_found}
end

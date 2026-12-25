defmodule Ritmica.Catalog.SetupCatalog do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Repo}
  alias Ritmica.Catalog.{Category, Performer, Service}

  def read(actor, org, branch_id) do
    Access.run(actor, org, :manage, fn
      %{role: :owner} = member ->
        with :ok <- check_branch(member, branch_id) do
          staff =
            from(p in Performer,
              where:
                p.organization_id == ^org and not p.archived and not p.dismissed and
                  is_nil(p.dismissed_at),
              select: p.id
            )

          services = from(s in Service, where: s.organization_id == ^org)

          {:ok,
           %{
             performer_id: first_id(staff),
             local_performer_id: assigned(staff, branch_id),
             category?:
               Repo.exists?(
                 from(c in Category,
                   where: c.organization_id == ^org and is_nil(c.owner_branch_id)
                 )
               ),
             service_id: first_id(from(s in services, select: s.id)),
             local_service_id: local_service(services, branch_id),
             shared_service_id: shared_service(services, false),
             unified_service_id: shared_service(services, true)
           }}
        end

      _ ->
        {:error, :forbidden}
    end)
  end

  defp first_id(query), do: Repo.one(from(item in query, order_by: item.id, limit: 1))

  defp local_service(_, nil), do: nil

  defp local_service(services, branch) do
    first_id(from(s in services, where: s.owner_branch_id == ^branch, select: s.id))
  end

  defp shared_service(services, unified) do
    first_id(
      from(s in services,
        where: is_nil(s.owner_branch_id) and s.unified == ^unified,
        select: s.id
      )
    )
  end

  defp check_branch(_, nil), do: :ok

  defp check_branch(member, id) do
    with {:ok, _} <- Access.branch(member, id), do: :ok
  end

  defp assigned(_, nil), do: nil

  defp assigned(staff, branch_id) do
    first_id(
      from(p in staff,
        join: a in "performer_branches",
        on: a.organization_id == p.organization_id and a.performer_id == p.id,
        where: a.branch_id == ^branch_id and a.active
      )
    )
  end
end

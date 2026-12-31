defmodule Ritmica.Identity.Ownership do
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Identity.Membership

  def owns_organizations?(actor, ids) do
    ids = Enum.uniq(ids)

    owned =
      Repo.all(
        from(m in Membership,
          where:
            m.account_id == ^actor and m.organization_id in ^ids and m.role == :owner and
              is_nil(m.revoked_at),
          order_by: m.organization_id,
          select: m.organization_id,
          lock: "FOR SHARE"
        )
      )

    if Ritmica.RelationRead.enabled?(:d) do
      :ok =
        Ritmica.RelationRead.grouped(
          Ritmica.Identity.RelationDirectory,
          {:identity, :owned_companies},
          {:account, actor},
          Enum.map(owned, &{:company, &1})
        )
    end

    length(owned) == length(ids)
  end
end

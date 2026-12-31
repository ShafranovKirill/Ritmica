defmodule Ritmica.Catalog.ScheduleStaff do
  @moduledoc "Staff visibility and ordered row locks for scheduling."
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Catalog.{AssignmentRead, Performer}

  def assigned?(branch, performer_id),
    do: AssignmentRead.assigned?(branch.organization_id, :performer, performer_id, branch.id)

  def performers(%Access{} = member) do
    query = from(p in Performer, where: p.organization_id == ^member.organization_id)

    if Ritmica.Permissions.own_only?(member),
      do:
        from(p in query,
          where: p.account_id == ^member.account_id and is_nil(p.dismissed_at) and not p.archived
        ),
      else: query
  end

  def lock_performers(organization_id, ids, mode, opts \\ []) do
    ids = Enum.uniq(ids)

    query =
      from(p in Performer,
        where: p.organization_id == ^organization_id and p.id in ^ids,
        order_by: p.id
      )

    query =
      case mode do
        :read -> from(p in query, lock: "FOR SHARE")
        :write -> from(p in query, lock: "FOR NO KEY UPDATE")
      end

    Repo.all(query, opts)
  end
end

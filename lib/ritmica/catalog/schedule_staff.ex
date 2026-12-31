defmodule Ritmica.Catalog.ScheduleStaff do
  @moduledoc "Staff visibility and ordered row locks for scheduling."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Catalog.{Assignments, Performer}

  def assigned?(branch, performer_id),
    do: Assignments.assigned?(branch.organization_id, :performer, performer_id, branch.id)

  defdelegate performers(member), to: Ritmica.Catalog.AssignmentRead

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

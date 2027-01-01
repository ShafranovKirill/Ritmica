defmodule Ritmica.Catalog.ScheduleStaff do
  @moduledoc "Staff visibility and ordered row locks for scheduling."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Catalog.{Assignments, Performer}

  def assigned?(branch, performer_id),
    do: Assignments.assigned?(branch.organization_id, :performer, performer_id, branch.id)

  # Called under the journal membership, branch and ordered staff locks.
  # The same rows contain the ownership fields used by performers/1.
  def assigned_all?(
        %Ritmica.Access{organization_id: org} = member,
        %{organization_id: org} = branch,
        [_ | _] = locked
      ) do
    own = Ritmica.Permissions.own_only?(member)

    visible =
      Enum.all?(locked, fn person ->
        person.organization_id == org and is_nil(person.dismissed_at) and not person.archived and
          (not own or person.account_id == member.account_id)
      end)

    visible and
      case locked do
        [person] -> assigned?(branch, person.id)
        people -> common_location?(org, branch.id, people)
      end
  end

  def assigned_all?(_, _, _), do: false

  @window_key {:catalog, :window_location}

  defp common_location?(org, branch, locked) do
    sources = Enum.map(locked, &{:performer, &1.id})
    targets = [location: branch]
    request = %{sources: sources, targets: targets, mode: :all, result: :complete}
    dir = Ritmica.Catalog.RelationDirectory
    grant = make_ref()
    Process.put({Ritmica.Catalog.Relations, grant}, {org, sources, targets})

    try do
      Relix.Relations.Observer.measure(
        dir,
        @window_key,
        {:search_set, sources},
        Ritmica.RelationRead.observer(),
        fn ->
          Relix.Relations.Search.run(dir, grant, @window_key, request)
        end
      ) == {:ok, targets}
    after
      Process.delete({Ritmica.Catalog.Relations, grant})
    end
  end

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

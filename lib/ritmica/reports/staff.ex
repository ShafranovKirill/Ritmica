defmodule Ritmica.Reports.Staff do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Permissions, Repo, Reports}
  alias Ritmica.Catalog.Performer
  alias Ritmica.Reports.{Analytics, Finance}
  alias Ritmica.Scheduling.{Booking, Scope, Session}

  def read(actor, org, branch_ids, start, stop, performer_id) do
    Analytics.snapshot(fn ->
      Access.run_in_block(actor, org, :network_reports, :reports_and_payroll, fn member ->
        with {:ok, days} <- Reports.validate_period(start, stop),
             {:ok, branches} <-
               Reports.select_branches(Repo.all(Access.branches(member)), branch_ids),
             performers <- performers(org),
             {:ok, selected} <- select_performers(performers, performer_id) do
          {:ok, %{performers: performers, rows: rows(org, branches, days, selected)}}
        end
      end)
    end)
  end

  def personal(actor, org, branch_id, start, stop) do
    Analytics.snapshot(fn ->
      Access.run_in_block(actor, org, :personal_stats, :reports_and_payroll, fn member ->
        with true <- Permissions.own_only?(member),
             {:ok, days} <- Reports.validate_period(start, stop),
             {:ok, performer} <- linked_performer(member),
             {:ok, branch} <- Access.branch(member, branch_id),
             true <- Scope.assigned?(branch, performer.id) do
          [row] = rows(org, [branch], days, [performer])
          {:ok, row}
        else
          false -> {:error, :forbidden}
          error -> error
        end
      end)
    end)
  end

  defp linked_performer(member) do
    query = from(p in Scope.performers(member), select: map(p, [:id, :name]))

    case Repo.one(query) do
      nil -> {:error, :staff_profile_required}
      performer -> {:ok, performer}
    end
  end

  defp performers(org) do
    Repo.all(
      from(p in Performer,
        where: p.organization_id == ^org,
        order_by: [p.name, p.id],
        select: map(p, [:id, :name, :thumbnail_data])
      )
    )
  end

  defp select_performers(performers, nil), do: {:ok, performers}

  defp select_performers(performers, id) do
    case Enum.find(performers, &(&1.id == id)) do
      nil -> {:error, :not_found}
      performer -> {:ok, [performer]}
    end
  end

  defp rows(org, branches, days, performers) do
    branch_ids = Enum.map(branches, & &1.id)
    names = Map.new(performers, &{&1.id, &1.name})
    ids = Map.keys(names)

    assigned =
      Repo.all(
        from(a in "performer_branches",
          where:
            a.organization_id == ^org and a.branch_id in ^branch_ids and a.performer_id in ^ids,
          select: [a.branch_id, a.performer_id]
        )
      )

    cohort =
      from(b in Analytics.bounded(branches, days, Booking),
        left_join: s in Session,
        on: s.organization_id == b.organization_id and s.id == b.session_id,
        where: b.organization_id == ^org and coalesce(s.performer_id, b.performer_id) in ^ids
      )

    visits =
      from([b, s] in Reports.counted(cohort),
        group_by: [b.branch_id, coalesce(s.performer_id, b.performer_id), b.status],
        select: {[b.branch_id, coalesce(s.performer_id, b.performer_id)], b.status, count()}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), fn {_, status, count} -> {status, count} end)
      |> Map.new(fn {key, statuses} -> {key, Map.new(statuses)} end)

    revenue =
      from([b, s] in cohort,
        select: %{
          id: b.id,
          bucket: fragment("ARRAY[?, ?]", b.branch_id, coalesce(s.performer_id, b.performer_id))
        }
      )
      |> Finance.grouped_visits()

    (assigned ++ Map.keys(visits) ++ Map.keys(revenue))
    |> Enum.uniq()
    |> Enum.map(fn [branch, performer] = key ->
      %{
        branch_id: branch,
        performer_id: performer,
        name: Map.fetch!(names, performer),
        visits: Map.get(visits, key, %{}),
        revenue: Map.get(revenue, key, %{})
      }
    end)
    |> Enum.sort_by(&{String.downcase(&1.name), &1.performer_id, &1.branch_id})
  end
end

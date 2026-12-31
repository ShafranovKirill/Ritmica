defmodule Ritmica.Catalog.BranchSettings do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Audit, Repo}
  alias Ritmica.Catalog.{Assignments, BranchScope, Category, Service}

  def categories(org, branch) do
    from(c in BranchScope.visible(Category, branch),
      as: :category,
      where: c.organization_id == ^org,
      left_join: pref in "branch_category_settings",
      as: :category_setting,
      on: pref.branch_id == ^branch and pref.category_id == c.id,
      order_by: [asc_nulls_last: pref.position, asc_nulls_last: c.position, asc: c.id],
      select_merge: %{branch_visible: coalesce(pref.visible, true)}
    )
    |> Category.with_details()
  end

  def move_branch_category(actor, org, branch, source, target) do
    Access.run(actor, org, :edit_branch, fn member ->
      with {:ok, _} <- Assignments.lock_branch(member, branch) do
        ids =
          categories(org, branch)
          |> exclude(:select)
          |> select([c], c.id)
          |> lock([c], fragment("FOR KEY SHARE OF ?", c))
          |> Repo.all()

        with true <- source in ids,
             index when is_integer(index) <- Enum.find_index(ids, &(&1 == target)) do
          rows =
            ids
            |> List.delete(source)
            |> List.insert_at(index, source)
            |> Enum.with_index(1)
            |> Enum.map(fn {id, position} ->
              %{organization_id: org, branch_id: branch, category_id: id, position: position}
            end)

          Repo.insert_all("branch_category_settings", rows,
            conflict_target: [:organization_id, :branch_id, :category_id],
            on_conflict: {:replace, [:position]}
          )

          Audit.record(actor, org, "category.reordered", source, branch)
        else
          _ -> {:error, :not_found}
        end
      end
    end)
  end

  def set_branch_visibility(actor, org, branch, kind, id, visible)
      when kind in [:category, :service] and is_integer(id) and is_boolean(visible) do
    Access.run(actor, org, :edit_branch, fn member ->
      with {:ok, _} <- Assignments.lock_branch(member, branch),
           :ok <- set_visible(org, branch, kind, id, visible) do
        Audit.record(actor, org, "#{kind}.visibility_changed", id, branch)
      end
    end)
  end

  def set_branch_visibility(_, _, _, _, _, _), do: {:error, :invalid_selection}

  defp set_visible(org, branch, :category, id, visible) do
    network =
      from(c in BranchScope.visible(Category, branch),
        where: c.organization_id == ^org and c.id == ^id and is_nil(c.owner_branch_id),
        lock: "FOR SHARE"
      )

    with {:ok, _} <- Access.found(Repo.one(network)) do
      Repo.insert_all(
        "branch_category_settings",
        [%{organization_id: org, branch_id: branch, category_id: id, visible: visible}],
        conflict_target: [:organization_id, :branch_id, :category_id],
        on_conflict: {:replace, [:visible]}
      )

      :ok
    end
  end

  defp set_visible(org, branch, :service, id, visible) do
    query =
      from(a in "service_branches",
        join: s in Service,
        on: a.service_id == s.id,
        where:
          a.organization_id == ^org and a.branch_id == ^branch and a.service_id == ^id and
            a.active and is_nil(s.owner_branch_id)
      )

    case Repo.update_all(query, set: [visible: visible]) do
      {1, _} -> :ok
      _ -> {:error, :not_found}
    end
  end

  # Only called after locking the category in its owner transaction. Include
  # services hidden from the editor. No IDs are returned to the caller.
  def category_used?(org, id, opts) do
    query = from(s in Service, where: s.organization_id == ^org and s.category_id == ^id)

    if Assignments.enabled?(:service) do
      n = Repo.aggregate(query, :count, :id, opts)
      question = %{key: {:catalog, :category_services}, scope: :network}

      result =
        Ritmica.RelationRead.count(
          Ritmica.Catalog.RelationDirectory,
          question,
          {:category, id},
          n,
          %{kind: :direct}
        )

      result != :ok or n > 0
    else
      Repo.exists?(query, opts)
    end
  end

  defp verify_category(key, id, refs) do
    Ritmica.RelationRead.grouped(
      Ritmica.Catalog.RelationDirectory,
      {:catalog, key},
      {:category, id},
      refs
    )
  end

  def category_assignments_fit(_, _, []), do: :ok

  def category_assignments_fit(org, category, ids) do
    outside =
      from(s in Service,
        join: a in "service_branches",
        on: a.service_id == s.id,
        where:
          s.organization_id == ^org and s.category_id == ^category and a.active and
            a.branch_id not in ^ids
      )

    if Assignments.enabled?(:service) do
      pairs = Repo.all(from([s, a] in outside, select: {s.id, a.branch_id}))
      refs = for pair <- Enum.sort(pairs), do: {:service_assignment, pair}

      with :ok <- verify_category(:category_assignments, category, refs) do
        if pairs == [], do: :ok, else: {:error, :invalid_selection}
      end
    else
      if Repo.exists?(outside), do: {:error, :invalid_selection}, else: :ok
    end
  end
end

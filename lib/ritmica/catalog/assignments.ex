defmodule Ritmica.Catalog.Assignments do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Audit, RelationRead, Repo, Spaces}
  alias Ritmica.Catalog.{Offering, Performer, RelationDirectory, Service}

  def enabled?(:performer), do: RelationRead.enabled?(:a)
  def enabled?(kind) when kind in [:service, :category],
    do: RelationRead.enabled?(:a) or RelationRead.enabled?(:services)

  def list(actor, org, kind) do
    with {:ok, rows} <- pairs(actor, org, kind), do: {:ok, group(rows)}
  end

  def group(rows), do: Enum.group_by(rows, &elem(&1, 0), &elem(&1, 1))

  def pairs(actor, org, kind) do
    Access.run(actor, org, permission(kind), fn _ ->
      {table, key, _} = scope(kind)

      rows =
        Repo.all(
          from(a in table,
            where: a.organization_id == ^org and a.active == true,
            select: {field(a, ^key), a.branch_id}
          )
        )

      {:ok, rows}
    end)
  end

  def preview(actor, org, kind, id, branches, revision) do
    Access.run(actor, org, permission(kind), fn member ->
      with {:ok, plan} <- plan(member, kind, id, branches, revision),
           :ok <- category_targets(plan.record, plan.targets) do
        {:ok, %{rows: plan.upcoming, token: token(plan)}}
      end
    end)
  end

  def replace(actor, org, kind, id, branches, revision, confirmation, spaces \\ %{}) do
    Access.run(actor, org, permission(kind), fn member ->
      # Booking and scheduling commands hold a shared branch lock before resolving availability.
      with :ok <- space_permissions(member, spaces),
           :ok <- lock_branches(member, kind, id, branches),
           {:ok, plan} <- plan(member, kind, id, branches, revision, true),
           :ok <- category_targets(plan.record, plan.targets),
           :ok <- confirm(plan, confirmation),
           :ok <- apply_changes(actor, org, kind, id, plan),
           {:ok, changed?} <-
             save_service_spaces(actor, org, kind, id, branches, spaces, plan.remove),
           {:ok, record} <- touch(plan, changed?) do
        {:ok, record}
      end
    end)
  end

  # Validate the withdrawal against the original revision, then apply service and branch
  # edits in one transaction. Category restrictions are checked against the edited service.
  def edit_service(actor, org, id, targets, staff_branches, revision, confirmation, persist) do
    edit_service(actor, org, id, targets, staff_branches, revision, confirmation, persist, %{})
  end

  def edit_service(
        actor,
        org,
        id,
        targets,
        staff_branches,
        revision,
        confirmation,
        persist,
        spaces
      ) do
    Access.run(actor, org, :network_catalog, fn member ->
      with :ok <- space_permissions(member, spaces),
           :ok <- lock_branches(member, :service, id, targets, staff_branches),
           {:ok, plan} <- plan(member, :service, id, targets, revision, true),
           :ok <- confirm_service(plan, confirmation),
           {:ok, saved} <- persist.(),
           :ok <- category_targets(saved, plan.targets),
           :ok <- apply_changes(actor, org, :service, id, plan),
           {:ok, changed?} <-
             save_service_spaces(actor, org, :service, id, targets, spaces, plan.remove) do
        touch(%{plan | record: saved}, changed?)
      end
    end)
  end

  defp save_service_spaces(actor, org, :service, id, branches, spaces, removed) do
    spaces = Map.drop(spaces, removed ++ Enum.map(removed, &Integer.to_string/1))

    with {:ok, changed} <- set_service_spaces(actor, org, id, branches, spaces),
         :ok <- Spaces.validate_settings(org, branches ++ removed, id) do
      {:ok, changed}
    end
  end

  defp save_service_spaces(_actor, _org, _kind, _id, _branches, _spaces, _removed),
    do: {:ok, false}

  @doc false
  def set_service_spaces(actor, org, id, branches, spaces) do
    changed? = service_spaces_changed?(org, id, spaces)

    case Spaces.assign_service(org, id, branches, spaces, actor) do
      :ok ->
        {:ok, changed?}

      {:error, reason}
      when reason in [:invalid_selection, :invalid_space_selection, :not_found] ->
        {:error, {:invalid_field, :space_ids}}

      result ->
        result
    end
  end

  @doc false
  def service_spaces_changed?(_org, _id, spaces) when spaces == %{}, do: false

  def service_spaces_changed?(org, id, spaces) when is_map(spaces) do
    branches = spaces |> Map.keys() |> Enum.map(&space_id/1)
    options = Spaces.service_options(org, Enum.filter(branches, &is_integer/1), id)

    Enum.any?(spaces, fn {branch, ids} ->
      selected = for space <- Map.get(options, space_id(branch), []), space.selected, do: space.id

      !is_list(ids) or MapSet.new(Enum.map(ids, &space_id/1)) != MapSet.new(selected)
    end)
  end

  def service_spaces_changed?(_org, _id, _spaces), do: true

  defp space_id(value) do
    case Ecto.Type.cast(:id, value) do
      {:ok, id} -> id
      :error -> nil
    end
  end

  defp space_permissions(_member, spaces) when spaces == %{}, do: :ok

  defp space_permissions(member, spaces) when is_map(spaces) do
    if Ritmica.Permissions.available?(member, :edit_branch),
      do: :ok,
      else: {:error, :forbidden}
  end

  defp space_permissions(_member, _), do: {:error, {:invalid_field, :space_ids}}

  def service_transaction(actor, org, id, branches, callback) do
    Access.run(actor, org, :network_catalog, fn member ->
      with :ok <- lock_branches(member, :service, id, branches), do: callback.()
    end)
  end

  defp confirm_service(%{remove: [_ | _]} = plan, nil),
    do: {:error, {:assignment_review, %{rows: plan.upcoming, token: token(plan)}}}

  defp confirm_service(plan, confirmation), do: confirm(plan, confirmation)

  defp permission(:service), do: :network_catalog
  defp permission(:performer), do: :manage

  def assign_performer(actor, org, branch_id, performer_id) do
    Ritmica.Access.for_account(actor, org, :manage, fn context, member ->
      opts = [prefix: Ritmica.OrganizationStorage.prefix(context)]

      with {:ok, branch} <- lock_branch(member, branch_id, opts),
           {:ok, performer} <- record(org, :performer, performer_id, true, opts) do
        row = %{organization_id: org, branch_id: branch.id, performer_id: performer.id}

        if assigned?(org, :performer, performer.id, branch.id, opts) do
          {:ok, row}
        else
          with :ok <- write(actor, org, :performer, performer.id, branch.id, true, opts),
               {:ok, _} <- touch(%{record: performer, add: [branch.id], remove: []}),
               do: {:ok, row}
        end
      end
    end)
  end

  def lock_branch(member, branch_id, opts \\ []),
    do:
      Ritmica.Organizations.Directory.schedule_branch(
        member,
        member.organization_id,
        branch_id,
        :write,
        opts
      )

  def assigned?(org, kind, id, branch, opts \\ []) do
    {table, key, _} = scope(kind)

    Repo.exists?(
      where(rows(table, key, org, id), [a], a.branch_id == ^branch and a.active == true),
      opts
    )
  end

  # Keep the existing programmatic offering upsert usable for imports and seeds.
  # An explicit withdrawal always wins. The workplace editor requires prior assignment.
  def assign_legacy_service(actor, org, service_id, branch_id, opts \\ []) do
    with {:ok, service} <- record(org, :service, service_id, true, opts),
         :ok <- local_assignment(service, branch_id),
         :ok <- category_targets(service, [branch_id]) do
      case Repo.one(
             from(a in rows("service_branches", :service_id, org, service_id),
               where: a.branch_id == ^branch_id,
               select: a.active
             ),
             opts
           ) do
        true ->
          :ok

        false ->
          {:error, :not_found}

        nil ->
          with :ok <- write(actor, org, :service, service_id, branch_id, true, opts),
               {:ok, _} <- touch(%{record: service, add: [branch_id], remove: []}),
               do: :ok
      end
    end
  end

  defp category_targets(%Service{category_id: id} = service, selected) when not is_nil(id) do
    case Repo.get!(Ritmica.Catalog.Category, id, prefix: Ecto.get_meta(service, :prefix)) do
      %{unified: true} ->
        :ok

      %{branch_ids: ids} ->
        with :ok <- locations(:category, id, ids) do
          if ids == [] or Enum.all?(selected, &(&1 in ids)),
            do: :ok,
            else: {:error, :invalid_selection}
        end
    end
  end

  defp category_targets(_, _), do: :ok

  defp locations(kind, id, ids) do
    if enabled?(kind) do
      key =
        case kind do
          :service -> :service_locations
          :performer -> :performer_locations
          :category -> :category_locations
        end

      refs = for branch <- Enum.sort(ids), do: {:location, branch}
      RelationRead.grouped(RelationDirectory, {:catalog, key}, {kind, id}, refs)
    else
      :ok
    end
  end

  defp local_assignment(%{owner_branch_id: owner}, branch) when owner in [nil, branch], do: :ok
  defp local_assignment(_, _), do: {:error, :not_found}

  def available(binding) do
    performer =
      from(a in "performer_branches",
        where:
          a.organization_id == parent_as(^binding).organization_id and
            a.branch_id == parent_as(^binding).branch_id and
            a.performer_id == parent_as(^binding).performer_id and a.active == true,
        select: 1
      )

    service =
      from(a in "service_branches",
        join: s in Service,
        on: s.id == a.service_id,
        left_join: pref in "branch_category_settings",
        on: pref.branch_id == a.branch_id and pref.category_id == s.category_id,
        where:
          a.organization_id == parent_as(^binding).organization_id and
            a.branch_id == parent_as(^binding).branch_id and
            a.service_id == parent_as(^binding).service_id and a.active == true and
            a.visible == true and coalesce(pref.visible, true),
        select: 1
      )

    dynamic(exists(subquery(performer)) and exists(subquery(service)))
  end

  defp lock_branches(member, kind, id, branches, extra \\ [])

  defp lock_branches(member, kind, id, branches, extra)
       when is_list(branches) and (is_integer(id) or is_nil(id)) do
    {table, key, _} = scope(kind)
    org = member.organization_id

    existing =
      if is_nil(id),
        do: [],
        else:
          Repo.all(
            from(a in rows(table, key, org, id), where: a.active == true, select: a.branch_id)
          )

    selected = Enum.filter(branches, &is_integer/1)
    ids = Enum.uniq(existing ++ selected ++ extra)

    Repo.all(
      from(b in Access.branches(member),
        where: b.id in ^ids,
        order_by: b.id,
        lock: "FOR NO KEY UPDATE"
      )
    )

    :ok
  end

  defp lock_branches(_, _, _, _, _), do: {:error, :not_found}

  defp plan(member, kind, id, branches, revision, lock? \\ false) do
    org = member.organization_id
    {table, key, _} = scope(kind)
    allowed = Repo.all(from(b in Access.branches(member), select: b.id))

    with true <- is_list(branches) and Enum.all?(branches, &(&1 in allowed)),
         {:ok, record} <- record(org, kind, id, lock?),
         true <- is_nil(Map.get(record, :owner_branch_id)) and !Map.get(record, :unified, false),
         :ok <- Repo.check_revision(record, revision),
         current <-
           Repo.all(
             from(a in rows(table, key, org, id), where: a.active == true, select: a.branch_id)
           ),
         :ok <- locations(kind, id, current),
         selected <- MapSet.new(branches),
         :ok <- locations(kind, id, selected) do
      existing = MapSet.new(current)
      add = selected |> MapSet.difference(existing) |> Enum.sort()

      remove =
        existing
        |> MapSet.intersection(MapSet.new(allowed))
        |> MapSet.difference(selected)
        |> Enum.sort()

      targets = MapSet.union(existing, selected) |> MapSet.difference(MapSet.new(remove))

      {:ok,
       %{
         record: record,
         add: add,
         remove: remove,
         targets: targets,
         upcoming: Ritmica.ReservationFacts.upcoming(org, key, id, remove)
       }}
    else
      false -> {:error, :not_found}
      error -> error
    end
  end

  defp record(org, kind, id, lock?, opts \\ [])

  defp record(org, kind, id, lock?, opts) when is_integer(id) do
    {_, _, schema} = scope(kind)
    query = from(r in schema, where: r.organization_id == ^org and r.id == ^id)
    query = if lock?, do: lock(query, "FOR NO KEY UPDATE"), else: query
    Access.found(Repo.one(query, opts))
  end

  defp record(_, _, _, _, _), do: {:error, :not_found}

  defp rows(table, key, org, id) do
    from(a in table, where: a.organization_id == ^org and field(a, ^key) == ^id)
  end

  defp confirm(%{remove: []}, _), do: :ok

  defp confirm(plan, confirmation) do
    if token(plan) == confirmation, do: :ok, else: {:error, :review_assignments}
  end

  defp token(plan) do
    data = {plan.record.id, Repo.revision(plan.record), plan.add, plan.remove, plan.upcoming}
    :crypto.hash(:sha256, :erlang.term_to_binary(data)) |> Base.url_encode64(padding: false)
  end

  defp apply_changes(actor, org, kind, id, plan) do
    changes = Enum.map(plan.add, &{&1, true}) ++ Enum.map(plan.remove, &{&1, false})

    Enum.reduce_while(changes, :ok, fn {branch, active}, :ok ->
      case write(actor, org, kind, id, branch, active) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp write(actor, org, kind, id, branch, active, opts \\ []) do
    {table, key, _} = scope(kind)
    row = %{key => id, organization_id: org, branch_id: branch, active: active}

    Repo.insert_all(
      table,
      [row],
      Keyword.merge(opts,
        conflict_target: [:organization_id, key, :branch_id],
        on_conflict: {:replace, [:active]}
      )
    )

    unless active do
      query =
        from(o in Offering,
          where:
            o.organization_id == ^org and o.branch_id == ^branch and field(o, ^key) == ^id and
              o.public
        )

      Repo.update_all(query, [set: [public: false, updated_at: DateTime.utc_now()]], opts)
    end

    action = if active, do: "branch_assigned", else: "branch_withdrawn"

    with {:ok, _} <- Audit.record(actor, org, "#{kind}.#{action}", id, branch, nil, opts), do: :ok
  end

  defp touch(plan, spaces_changed? \\ false)

  defp touch(%{record: record, add: [], remove: []}, false), do: {:ok, record}

  defp touch(%{record: record}, _spaces_changed?) do
    record |> Ecto.Changeset.change(updated_at: DateTime.utc_now()) |> Repo.update()
  end

  defp scope(:performer), do: {"performer_branches", :performer_id, Performer}
  defp scope(:service), do: {"service_branches", :service_id, Service}

  def assign_new_service(actor, %Service{} = item, nil, branch),
    do: assign_legacy_service(actor, item.organization_id, item.id, branch)

  def assign_new_service(_, _, _, _), do: :ok

  def legacy_assignment(actor, offering, opts) do
    %{organization_id: org, branch_id: branch, service_id: service, performer_id: performer} =
      offering

    with true <- assigned?(org, :performer, performer, branch, opts),
         :ok <- assign_legacy_service(actor, org, service, branch, opts) do
      :ok
    else
      false ->
        {:error,
         Ecto.Changeset.add_error(
           Ecto.Changeset.change(offering),
           :performer_id,
           "does not exist"
         )}

      {:error, :not_found} ->
        {:error,
         Ecto.Changeset.add_error(Ecto.Changeset.change(offering), :service_id, "does not exist")}
    end
  end
end

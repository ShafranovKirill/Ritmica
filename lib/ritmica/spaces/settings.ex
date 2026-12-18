defmodule Ritmica.Spaces.Settings do
  @moduledoc false
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Audit, Repo}
  alias Ritmica.Spaces.Directory
  alias Ritmica.Spaces.{Closure, Service, Space}

  # The caller locks the branch before loading current settings or changing any branch fields.
  def save(actor, branch, drafts, opts) do
    existing = Directory.settings(branch.organization_id, branch.id, include_archived: true)

    drafts =
      case {drafts, existing} do
        {nil, []} -> [Directory.default_attrs()]
        {nil, _} -> []
        {rows, _} -> rows
      end

    with {:ok, prepared} <- prepare(branch, drafts, existing),
         :ok <- validate_result(branch, prepared, existing),
         {:ok, _} <- persist(actor, branch, prepared, opts),
         :ok <- Ritmica.Spaces.Availability.validate_settings(branch.organization_id, [branch.id]) do
      :ok
    else
      {:error, {:space_conflict, id, message, dates}} ->
        index = Enum.find_index(drafts, &(to_string(value(&1, :id)) == to_string(id)))

        if index,
          do:
            {:error,
             {:space, index,
              add_error(change(%Space{}), :name, "Конфликт расписания · " <> message,
                dates: dates
              )}},
          else:
            {:error,
             add_error(change(branch), :opening_hours, "Конфликт расписания · " <> message,
               dates: dates
             )}

      other ->
        other
    end
  end

  defp prepare(branch, drafts, existing) when is_list(drafts) do
    indexed = Map.new(existing, &{&1.id, &1})
    by_key = existing |> Enum.reject(&is_nil(&1.draft_key)) |> Map.new(&{&1.draft_key, &1})
    allowed = Directory.available_services(branch.organization_id, [branch.id])[branch.id] || []
    position = next_position(existing)
    full_order? = length(drafts) >= Enum.count(existing, &is_nil(&1.archived_at))

    drafts
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn {attrs, index}, {:ok, acc, seen} ->
      with {:ok, space, key, copy} <- resolve(attrs, indexed, by_key),
           true <- is_nil(key) or not MapSet.member?(seen, key),
           {:ok, draft} <-
             draft_changes(
               branch,
               attrs,
               space,
               copy,
               allowed,
               draft_position(full_order?, space, position, index)
             ) do
        {:cont, {:ok, [{index, draft} | acc], MapSet.put(seen, key)}}
      else
        false -> {:halt, error(index, :id, "duplicate space")}
        {:error, %{errors: _} = changeset} -> {:halt, {:error, {:space, index, changeset}}}
        {:error, {field, message}} -> {:halt, error(index, field, message)}
      end
    end)
    |> case do
      {:ok, rows, _} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  defp prepare(_, _, _), do: error(0, :name, "invalid spaces")

  defp draft_position(true, _, _, index), do: index
  defp draft_position(false, %{id: nil}, position, index), do: position + index
  defp draft_position(false, space, _, _), do: space.position

  defp next_position(existing) do
    existing |> Enum.map(& &1.position) |> Enum.max(fn -> -1 end) |> Kernel.+(1)
  end

  defp resolve(attrs, indexed, by_key) when is_map(attrs) do
    raw_id = value(attrs, :id)
    draft_key = value(attrs, :draft_key)
    source_id = value(attrs, :duplicate_from_id)
    space = if blank?(raw_id), do: Map.get(by_key, draft_key), else: Map.get(indexed, id(raw_id))
    copy = Map.get(indexed, id(source_id))

    cond do
      not blank?(raw_id) and is_nil(space) ->
        {:error, {:id, "space does not belong to this branch"}}

      not blank?(source_id) and is_nil(copy) ->
        {:error, {:id, "space does not belong to this branch"}}

      not blank?(draft_key) and not valid_draft_key?(draft_key) ->
        {:error, {:id, "invalid draft key"}}

      space && not revision_matches?(space, value(attrs, :revision)) ->
        {:error, {:name, "space was changed. Reopen the branch"}}

      space ->
        {:ok, space, {:id, space.id}, nil}

      true ->
        {:ok, %Space{draft_key: if(blank?(draft_key), do: nil, else: draft_key)}, draft_key, copy}
    end
  end

  defp resolve(_, _, _), do: {:error, {:name, "invalid space"}}

  defp valid_draft_key?(key),
    do: is_binary(key) and byte_size(key) in 1..120 and not String.contains?(key, <<0>>)

  defp revision_matches?(_, revision) when revision in [nil, ""], do: true
  defp revision_matches?(space, revision), do: Repo.check_revision(space, revision) == :ok

  defp draft_changes(branch, attrs, space, copy, allowed, position) do
    source = if copy, do: %{space | photos: copy.photos}, else: space
    changes = Space.changeset(source, attrs, branch)

    changes = put_change(changes, :position, position)

    changes =
      if copy != nil and not changed?(changes, :photos),
        do: force_change(changes, :photos, copy.photos),
        else: changes

    changes = validate_services(changes, space, allowed)

    with {:ok, closures} <- closure_changes(attrs, space, branch),
         true <- changes.valid? do
      {:ok, %{changes: changes, original: space, closures: closures}}
    else
      false -> {:error, changes}
      {:error, message} -> {:error, add_error(changes, :closures, message)}
    end
  end

  defp validate_services(changes, space, allowed) do
    ids = get_field(changes, :service_ids) || []
    mode = get_field(changes, :service_mode)

    cond do
      mode == :all ->
        put_change(changes, :service_ids, [])

      Enum.any?(ids, &(&1 not in allowed)) ->
        add_error(changes, :service_ids, "contains a service unavailable in this branch")

      ids == [] and (is_nil(space.id) or space.service_mode == :all or space.service_ids != []) ->
        add_error(changes, :service_ids, "choose at least one service")

      true ->
        put_change(changes, :service_ids, ids |> Enum.uniq() |> Enum.sort())
    end
  end

  defp closure_changes(attrs, space, branch) do
    case value(attrs, :closures) do
      nil -> {:ok, if(space.id, do: space.closures, else: [])}
      rows when is_list(rows) -> parse_closures(rows, branch)
      _ -> {:error, "invalid closure"}
    end
  end

  defp parse_closures(rows, branch) do
    Enum.reduce_while(rows, {:ok, []}, fn
      attrs, {:ok, acc} when is_map(attrs) ->
        case Closure.changeset(attrs, branch) |> apply_action(:validate) do
          {:ok, closure} -> {:cont, {:ok, [closure | acc]}}
          {:error, _} -> {:halt, {:error, "enter a valid closure interval and reason"}}
        end

      _, _ ->
        {:halt, {:error, "invalid closure"}}
    end)
    |> case do
      {:ok, closures} ->
        if Enum.uniq_by(closures, &closure_interval/1) == closures,
          do: {:ok, Enum.reverse(closures)},
          else: {:error, "duplicate closure interval"}

      error ->
        error
    end
  end

  defp validate_result(branch, prepared, existing) do
    ids = MapSet.new(prepared, fn {_, draft} -> draft.original.id end)
    remaining = Enum.reject(existing, &MapSet.member?(ids, &1.id))

    active =
      for {index, space} <-
            Enum.map(prepared, fn {i, d} -> {i, apply_changes(d.changes)} end) ++
              Enum.map(remaining, &{nil, &1}),
          is_nil(space.archived_at),
          do: {index, space}

    with :ok <- validate_active_count(active, prepared),
         :ok <- validate_names(active) do
      validate_other_hours(branch, remaining)
    end
  end

  defp validate_active_count([_ | _], _), do: :ok

  defp validate_active_count([], [{index, _} | _]),
    do: error(index, :archived, "at least one active space is required")

  defp validate_active_count([], []),
    do: error(0, :archived, "at least one active space is required")

  defp validate_names(active) do
    duplicates = Enum.group_by(active, fn {_, space} -> space.name_key end)

    Enum.find_value(active, :ok, fn {index, space} ->
      if index != nil and length(duplicates[space.name_key]) > 1,
        do: error(index, :name, "has already been taken")
    end)
  end

  defp validate_other_hours(branch, spaces) do
    invalid =
      Enum.find(spaces, fn space ->
        is_nil(space.archived_at) and not Space.changeset(space, %{}, branch).valid?
      end)

    if invalid,
      do:
        {:error,
         add_error(change(branch), :opening_hours, "custom opening hours do not fit for %{space}",
           space: invalid.name
         )},
      else: :ok
  end

  defp persist(actor, branch, rows, opts) do
    Enum.reduce_while(rows, {:ok, nil}, fn {index, draft}, _ ->
      case persist_space(actor, branch, draft, opts) do
        :ok -> {:cont, {:ok, nil}}
        {:error, %Ecto.Changeset{} = changeset} -> {:halt, {:error, {:space, index, changeset}}}
        error -> {:halt, error}
      end
    end)
  end

  defp persist_space(
         actor,
         branch,
         %{original: original, changes: changes, closures: closures},
         opts
       ) do
    org = branch.organization_id
    ids = get_field(changes, :service_ids)
    old_closures = if original.id, do: original.closures, else: []
    closures_changed? = closure_facts(old_closures) != closure_facts(closures)
    services_changed? = original.service_ids != ids

    changed? =
      not is_nil(original.id) and
        (closures_changed? or services_changed? or Map.drop(changes.changes, [:archived]) != %{})

    if is_nil(original.id) or changed? do
      changes =
        changes
        |> put_change(:organization_id, org)
        |> put_change(:branch_id, branch.id)
        |> force_change(:updated_at, DateTime.utc_now())

      with {:ok, saved} <- Repo.insert_or_update(changes),
           :ok <- persist_services(saved, original.service_ids, ids),
           :ok <- persist_closures(saved, old_closures, closures),
           {:ok, _} <- audit(actor, branch, original, saved, opts) do
        :ok
      end
    else
      :ok
    end
  end

  defp persist_services(space, before, after_ids) do
    remove = before -- after_ids
    add = after_ids -- before

    if remove != [] do
      Repo.delete_all(
        from(s in Service,
          where:
            s.organization_id == ^space.organization_id and s.space_id == ^space.id and
              s.service_id in ^remove
        )
      )
    end

    if add != [] do
      Repo.insert_all(
        Service,
        Enum.map(
          add,
          &%{
            organization_id: space.organization_id,
            branch_id: space.branch_id,
            space_id: space.id,
            service_id: &1
          }
        )
      )
    end

    :ok
  end

  defp persist_closures(space, before, closures) do
    before_by_interval = Map.new(before, &{closure_interval(&1), &1})
    intervals = MapSet.new(closures, &closure_interval/1)
    remove = Enum.reject(before, &MapSet.member?(intervals, closure_interval(&1)))

    if remove != [] do
      ids = Enum.map(remove, & &1.id)
      Repo.delete_all(from(c in Closure, where: c.space_id == ^space.id and c.id in ^ids))
    end

    Enum.each(closures, fn row ->
      case before_by_interval[closure_interval(row)] do
        nil ->
          Repo.insert!(%{
            row
            | organization_id: space.organization_id,
              branch_id: space.branch_id,
              space_id: space.id
          })

        existing when existing.reason != row.reason ->
          existing |> change(reason: row.reason) |> Repo.update!()

        _ ->
          :ok
      end
    end)

    :ok
  end

  defp closure_facts(closures), do: Map.new(closures, &{closure_interval(&1), &1.reason})

  defp closure_interval(row),
    do:
      {DateTime.to_unix(row.starts_at, :microsecond), DateTime.to_unix(row.ends_at, :microsecond)}

  defp audit(_actor, _branch, _original, _saved, [{:new_branch, true}, {:audit, false}]),
    do: {:ok, nil}

  defp audit(actor, branch, original, saved, opts) do
    action =
      cond do
        is_nil(original.id) -> "space.created"
        original.archived_at == nil and saved.archived_at != nil -> "space.archived"
        original.archived_at != nil and saved.archived_at == nil -> "space.restored"
        true -> "space.updated"
      end

    branch_id = if opts[:new_branch], do: nil, else: branch.id
    Audit.record(actor, branch.organization_id, action, saved.id, branch_id, "space")
  end

  defp error(index, field, message),
    do: {:error, {:space, index, add_error(change(%Space{}), field, message)}}

  defp value(attrs, key), do: Map.get(attrs, key, Map.get(attrs, Atom.to_string(key)))
  defp blank?(value), do: value in [nil, ""]
  defp id(value) when is_integer(value), do: value

  defp id(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} -> id
      _ -> nil
    end
  end

  defp id(_), do: nil
end

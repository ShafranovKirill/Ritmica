defmodule Ritmica.Spaces.Assignments do
  @moduledoc false
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Audit, Repo}
  alias Ritmica.Spaces.Directory
  alias Ritmica.Spaces.{Service, Space}

  def service_options(org, branches, service_id \\ nil) do
    links = Directory.links(org, branches)
    available = if service_id, do: Directory.available_services(org, branches), else: %{}

    Repo.all(
      from(s in Directory.query(org, branches),
        where: is_nil(s.archived_at),
        order_by: [s.position, s.id],
        select: map(s, [:id, :branch_id, :name, :service_mode])
      )
    )
    |> Enum.group_by(& &1.branch_id, fn space ->
      all? = space.service_mode == :all
      ids = Map.get(links, space.id, [])

      service_available? =
        is_nil(service_id) or service_id in Map.get(available, space.branch_id, [])

      %{
        id: space.id,
        name: space.name,
        selected: service_available? and (all? or service_id in ids),
        all_services: all?,
        service_ids: ids
      }
    end)
  end

  # The catalog locks all previous and new branches before adjusting service availability.
  def assign_service(org, service_id, branches, selections, actor) do
    with {:ok, selections} <- normalize_selections(selections, branches),
         spaces = active_spaces(org, Map.keys(selections)),
         :ok <- validate_selection(selections, spaces),
         {:ok, _} <- prune_links(org, service_id, branches, actor),
         :ok <- assign(org, service_id, spaces, selections, actor) do
      :ok
    end
  end

  defp normalize_selections(nil, _), do: {:ok, %{}}

  defp normalize_selections(selections, branches) when is_map(selections) do
    Enum.reduce_while(selections, {:ok, %{}}, fn {branch, ids}, {:ok, acc} ->
      branch = parse_id(branch)

      if branch in branches and not Map.has_key?(acc, branch) and is_list(ids) do
        selected = MapSet.new(ids, &parse_id/1)

        if MapSet.member?(selected, nil),
          do: {:halt, invalid()},
          else: {:cont, {:ok, Map.put(acc, branch, selected)}}
      else
        {:halt, invalid()}
      end
    end)
  end

  defp normalize_selections(_, _), do: invalid()

  defp active_spaces(_, []), do: []

  defp active_spaces(org, branches) do
    Repo.all(
      from(s in Directory.query(org, branches), where: is_nil(s.archived_at), order_by: s.id)
    )
  end

  defp validate_selection(selections, spaces) do
    active = Enum.group_by(spaces, & &1.branch_id, & &1.id)

    if Enum.all?(selections, fn {branch, selected} ->
         MapSet.subset?(selected, MapSet.new(Map.get(active, branch, [])))
       end),
       do: :ok,
       else: invalid()
  end

  defp prune_links(org, service, branches, actor) do
    {_, removed} =
      Repo.delete_all(
        from(s in Service,
          where:
            s.organization_id == ^org and s.service_id == ^service and
              s.branch_id not in ^branches,
          select: %{id: s.space_id, organization_id: s.organization_id, branch_id: s.branch_id}
        )
      )

    Enum.reduce_while(removed, {:ok, nil}, fn row, _ ->
      Repo.update_all(from(s in Space, where: s.id == ^row.id and s.organization_id == ^org),
        set: [updated_at: DateTime.utc_now()]
      )

      case audit(row, actor) do
        {:ok, _} = success -> {:cont, success}
        error -> {:halt, error}
      end
    end)
  end

  defp assign(_, _, [], selections, _) when map_size(selections) == 0, do: :ok

  defp assign(org, service, spaces, selections, actor) do
    branches = Map.keys(selections)
    available = Directory.available_services(org, branches)
    links = Directory.links(org, branches)

    with :ok <- check_compatibility(service, spaces, links, available) do
      apply_selections(spaces, selections, links, available, service, actor)
    end
  end

  defp check_compatibility(service, spaces, links, available) do
    Ritmica.Spaces.Relations.check_compatibility(service, spaces, links, available)
  end

  defp apply_selections(spaces, selections, links, available, service, actor) do
    Enum.reduce_while(spaces, :ok, fn space, :ok ->
      selected? = MapSet.member?(Map.fetch!(selections, space.branch_id), space.id)
      current = Map.get(links, space.id, [])
      alternatives = Map.get(available, space.branch_id, [])

      case assign_one(space, service, selected?, current, alternatives, actor) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp assign_one(%Space{service_mode: :all}, _, true, _, _, _), do: :ok

  defp assign_one(%Space{service_mode: :all} = space, service, false, _, alternatives, actor) do
    with {:ok, saved} <- Repo.update(change(space, service_mode: :selected)),
         :ok <- insert_links(saved, List.delete(alternatives, service)),
         {:ok, _} <- audit(saved, actor) do
      :ok
    end
  end

  defp assign_one(space, service, selected?, current, _, actor) do
    if selected? == service in current do
      :ok
    else
      if selected? do
        insert_links(space, [service])
      else
        Repo.delete_all(
          from(s in Service,
            where:
              s.organization_id == ^space.organization_id and s.space_id == ^space.id and
                s.service_id == ^service
          )
        )
      end

      with {:ok, saved} <-
             Repo.update(force_change(change(space), :updated_at, DateTime.utc_now())),
           {:ok, _} <- audit(saved, actor) do
        :ok
      end
    end
  end

  defp insert_links(_, []), do: :ok

  defp insert_links(space, services) do
    Repo.insert_all(
      Service,
      Enum.map(
        services,
        &%{
          organization_id: space.organization_id,
          branch_id: space.branch_id,
          space_id: space.id,
          service_id: &1
        }
      ),
      on_conflict: :nothing
    )

    :ok
  end

  defp audit(space, actor) do
    Audit.record(
      actor,
      space.organization_id,
      "space.services_updated",
      space.id,
      space.branch_id,
      "space"
    )
  end

  defp parse_id(id) when is_integer(id) and id > 0, do: id

  defp parse_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} when id > 0 -> id
      _ -> nil
    end
  end

  defp parse_id(_), do: nil
  defp invalid, do: {:error, :invalid_space_selection}
end

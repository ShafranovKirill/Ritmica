defmodule Ritmica.Catalog.ServiceChange do
  @moduledoc "Commit the service, assignments, staff terms and prepayment settings together."
  alias Ritmica.{Catalog, Repo}
  alias Ritmica.Catalog.{Assignments, Category, Service}

  def save(actor, org, previous, attrs, scope, rows) do
    branch_id = scope[:branch_id]

    persist = fn ->
      Repo.transact(fn ->
        with {:ok, service} <- save_definition(actor, org, previous, attrs, scope, rows),
             {:ok, _} <- Ritmica.Catalog.ServiceStaff.save(actor, org, branch_id, service, rows),
             :ok <- sync_prepayment(actor, org, previous, service) do
          {:ok, service}
        end
      end)
    end

    if Map.has_key?(scope, :targets) do
      targets = scope.targets

      Assignments.service_transaction(actor, org, previous && previous.id, targets, fn ->
        maybe_service_receipt(actor, org, previous, attrs, persist)
      end)
    else
      persist.()
    end
  end

  defp new_category(actor, org, params, %{branch_id: id}) do
    Catalog.save_branch_item(actor, org, id, Category, nil, params, :new)
  end

  defp new_category(actor, org, params, _) do
    Catalog.save_network_category(actor, org, nil, params, [], nil)
  end

  defp maybe_service_receipt(actor, org, previous, attrs, persist) do
    requested = Map.get(attrs, "space_ids", %{})
    service_id = previous && previous.id

    if attrs["category_id"] == "new" or
         Assignments.service_spaces_changed?(org, service_id, requested) do
      persist.()
    else
      Ritmica.Undo.run(actor, org, :service, service_id, persist)
    end
  end

  defp save_definition(
         actor,
         org,
         previous,
         attrs,
         %{targets: targets, staff_branches: staff_branches} = scope,
         _rows
       ) do
    persist = fn -> persist_service(actor, org, previous, attrs, scope) end

    cond do
      Enum.any?(staff_branches, &(&1 not in targets)) ->
        {:error, :invalid_selection}

      previous ->
        Assignments.edit_service(
          actor,
          org,
          previous.id,
          targets,
          staff_branches,
          attrs["revision"],
          attrs["confirmation"],
          persist,
          Map.get(attrs, "space_ids", %{})
        )

      true ->
        with {:ok, service} <- persist.() do
          Assignments.replace(
            actor,
            org,
            :service,
            service.id,
            targets,
            Repo.revision(service),
            nil,
            Map.get(attrs, "space_ids", %{})
          )
        end
    end
  end

  defp save_definition(actor, org, previous, attrs, scope, rows) do
    with :ok <- Ritmica.Catalog.ServiceStaff.lock_branches(actor, org, scope.branch_id, rows),
         do: persist_service(actor, org, previous, attrs, scope)
  end

  defp sync_prepayment(actor, org, previous, service) do
    if service.prepayment_required != ((previous && previous.prepayment_required) || false) do
      case Ritmica.Payments.Settings.sync_service_prepayment(
             actor,
             org,
             service.id,
             service.prepayment_required
           ) do
        {:ok, _} -> :ok
        other -> other
      end
    else
      :ok
    end
  end

  defp persist_service(actor, org, service, %{"category_id" => "new"} = params, scope) do
    Repo.transact(fn ->
      case new_category(
             actor,
             org,
             %{"name" => params["category_name"], "format" => params["service_type"]},
             scope
           ) do
        {:ok, category} ->
          persist_service(actor, org, service, Map.put(params, "category_id", category.id), scope)

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error,
           %{
             changeset
             | errors:
                 Enum.map(changeset.errors, fn {:name, error} -> {:category_name, error} end)
           }}

        error ->
          error
      end
    end)
  end

  defp persist_service(actor, org, service, params, %{branch_id: branch_id}) do
    Catalog.save_branch_item(
      actor,
      org,
      branch_id,
      Service,
      service && service.id,
      params,
      if(service, do: params["revision"], else: :new)
    )
  end

  defp persist_service(actor, org, service, params, _) do
    if service,
      do: Catalog.update_service(actor, org, service.id, params, params["revision"]),
      else: Catalog.create_service(actor, org, params)
  end
end

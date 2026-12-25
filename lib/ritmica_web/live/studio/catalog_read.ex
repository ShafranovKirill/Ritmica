defmodule RitmicaWeb.StudioLive.CatalogSection.CatalogRead do
  @moduledoc false
  alias Ritmica.Catalog
  alias RitmicaWeb.StudioLive.ServiceEditor
  import RitmicaWeb.AdminFields, only: [id: 1]

  def load_network(actor, org, params, location) do
    with {:ok, categories} <- Catalog.list_categories(actor, org),
         {:ok, catalog} <- directory(actor, org, :network, params, location, categories),
         {:ok, assignments} <- Ritmica.Catalog.assignments(actor, org, :service),
         {:ok, spaces} <- Catalog.service_space_options(actor, org, :network),
         {:ok, staff} <- network_staff(actor, org, params),
         {:ok, card} <- card_data(actor, org, :network, params, catalog.services) do
      {:ok,
       Map.merge(catalog, %{
         pass_types: pass_types(actor, org, nil, params),
         assignments: assignments,
         spaces: spaces,
         staff: staff,
         card: card,
         location: location && location.id
       })}
    end
  end

  defp pass_types(actor, org, branch, params) do
    if params["add_service"] == "1" or not is_nil(params["service"]) do
      case Ritmica.BenefitTypes.list(actor, org, branch) do
        {:ok, types} -> Enum.filter(types, &(&1.kind == :pass))
        _ -> []
      end
    else
      []
    end
  end

  defp network_staff(actor, org, params) do
    if params["add_service"] == "1" or params["service"] do
      service_id = id(params["service"])

      with {:ok, branches} <- Ritmica.Organizations.list_branches(actor, org),
           {:ok, terms} <- Ritmica.Catalog.ServiceStaff.network_terms(actor, org, service_id),
           {:ok, staff} <- Catalog.directory_staff(actor, org) do
        {:ok,
         Enum.flat_map(branches, fn branch ->
           ServiceEditor.staff_rows(
             branch,
             Map.get(staff, branch.id, []),
             Map.get(terms, branch.id, []),
             service_id
           )
         end)}
      else
        {:error, :forbidden} -> {:ok, []}
        error -> error
      end
    else
      {:ok, []}
    end
  end

  defp card_data(actor, org, scope, params, services) do
    card = id(params["service_info"])

    if !params["service"] && params["add_service"] != "1" &&
         Enum.any?(services, &(&1.id == card)) do
      Catalog.ServiceStaff.placements(actor, org, card, scope)
    else
      {:ok, nil}
    end
  end

  def load_branch(_, _, nil, params) do
    {:ok,
     Map.merge(
       %{
         categories: [],
         services: [],
         filtered: [],
         category: id(params["category"]),
         query: search(params["q"])
       },
       %{
         local_services: [],
         performers: [],
         offerings: [],
         spaces: %{branches: [], options: %{}}
       }
     )}
  end

  def load_branch(actor, org, branch, params) do
    with {:ok, categories} <-
           Catalog.branch_categories(actor, org, branch.id, include_hidden: true),
         {:ok, catalog} <- directory(actor, org, branch.id, params, nil, categories),
         {:ok, spaces} <- Catalog.service_space_options(actor, org, branch.id),
         {:ok, performers} <- Catalog.branch_performers(actor, org, branch.id),
         {:ok, offerings} <- Catalog.list_offerings(actor, org, branch.id),
         {:ok, card} <- card_data(actor, org, branch.id, params, catalog.services) do
      {:ok,
       Map.merge(catalog, %{
         pass_types: pass_types(actor, org, branch.id, params),
         spaces: spaces,
         local_services: Enum.filter(catalog.service_options, &(&1.owner_branch_id == branch.id)),
         performers: performers,
         staff: ServiceEditor.staff_rows(branch, performers, offerings, id(params["service"])),
         offerings: offerings,
         card: card
       })}
    end
  end

  defp directory(actor, org, scope, params, location, categories) do
    filters = %{
      category: id(params["category"]),
      query: search(params["q"]),
      location: location && location.id,
      selected:
        Enum.reject(
          [id(params["service"]), id(params["service_info"]), setup_service(params)],
          &is_nil/1
        )
    }

    with {:ok, result} <- Catalog.service_directory(actor, org, scope, filters) do
      {:ok,
       Map.merge(result, %{
         categories: categories,
         category: filters.category,
         query: filters.query
       })}
    end
  end

  defp setup_service(%{"via" => "setup", "setup_service" => raw}), do: id(raw)
  defp setup_service(_), do: nil

  def search(text) when is_binary(text), do: String.slice(text, 0, 160)
  def search(_), do: ""
end

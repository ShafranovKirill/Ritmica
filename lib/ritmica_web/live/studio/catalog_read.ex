defmodule RitmicaWeb.StudioLive.CatalogSection.CatalogRead do
  @moduledoc false
  alias Ritmica.Catalog
  alias RitmicaWeb.StudioLive.ServiceEditor
  alias Ritmica.Catalog.Assignments
  import RitmicaWeb.AdminFields, only: [id: 1]

  def load_network(actor, org, params, location) do
    with {:ok, categories} <- Catalog.list_categories(actor, org),
         {:ok, services} <- Catalog.list_services(actor, org, with_photos: true),
         {:ok, assignments} <- Assignments.list(actor, org, :service),
         {:ok, spaces} <- Catalog.service_space_options(actor, org, :network),
         {:ok, staff} <- network_staff(actor, org, params) do
      catalog = filter(services, categories, params)

      filtered =
        if location,
          do: Enum.filter(catalog.filtered, &(location.id in Map.get(assignments, &1.id, []))),
          else: catalog.filtered

      {:ok,
       Map.merge(catalog, %{
         pass_types: pass_types(actor, org, nil, params),
         assignments: assignments,
         spaces: spaces,
         staff: staff,
         filtered: filtered,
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
           {:ok, terms} <- Ritmica.Catalog.ServiceStaff.network_terms(actor, org, service_id) do
        Enum.reduce_while(branches, {:ok, []}, fn branch, {:ok, rows} ->
          case Catalog.branch_performers(actor, org, branch.id) do
            {:ok, people} ->
              {:cont,
               {:ok,
                rows ++
                  ServiceEditor.staff_rows(
                    branch,
                    people,
                    Map.get(terms, branch.id, []),
                    service_id
                  )}}

            {:error, :forbidden} ->
              {:cont, {:ok, rows}}

            error ->
              {:halt, error}
          end
        end)
      end
    else
      {:ok, []}
    end
  end

  def load_branch(_, _, nil, params) do
    {:ok,
     Map.merge(filter([], [], params), %{
       local_services: [],
       performers: [],
       offerings: [],
       spaces: %{branches: [], options: %{}}
     })}
  end

  def load_branch(actor, org, branch, params) do
    with {:ok, categories} <-
           Catalog.branch_categories(actor, org, branch.id, include_hidden: true),
         {:ok, services} <- Catalog.branch_service_definitions(actor, org, branch.id),
         {:ok, spaces} <- Catalog.service_space_options(actor, org, branch.id),
         {:ok, performers} <- Catalog.branch_performers(actor, org, branch.id),
         {:ok, offerings} <- Catalog.list_offerings(actor, org, branch.id) do
      {:ok,
       Map.merge(filter(services, categories, params), %{
         pass_types: pass_types(actor, org, branch.id, params),
         spaces: spaces,
         local_services: Enum.filter(services, &(&1.owner_branch_id == branch.id)),
         performers: performers,
         staff: ServiceEditor.staff_rows(branch, performers, offerings, id(params["service"])),
         offerings: offerings
       })}
    end
  end

  defp filter(services, categories, params) do
    category = id(params["category"])
    query = search(params["q"])

    filtered =
      Enum.filter(services, fn service ->
        (is_nil(category) or category == service.category_id) and
          String.contains?(String.downcase(service.name), String.downcase(query))
      end)

    %{
      categories: categories,
      services: services,
      filtered: filtered,
      category: category,
      query: query
    }
  end

  def search(text) when is_binary(text), do: String.slice(text, 0, 160)
  def search(_), do: ""
end

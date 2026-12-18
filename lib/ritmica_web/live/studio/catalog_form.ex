defmodule RitmicaWeb.StudioLive.CatalogSection.CatalogForm do
  @moduledoc false
  alias Ritmica.Catalog
  alias RitmicaWeb.StudioLive.AssignmentEditor
  alias RitmicaWeb.StudioLive.ServiceEditor
  alias Ritmica.Catalog.Category
  import RitmicaWeb.AdminFields, only: [id: 1]

  def save_category(actor, org, category, params, %{action: :settings, branch: branch}) do
    Catalog.save_branch_item(
      actor,
      org,
      branch.id,
      Category,
      category && category.id,
      params,
      if(category, do: params["revision"], else: :new)
    )
  end

  def save_category(actor, org, category, params, _) do
    Catalog.save_network_category(
      actor,
      org,
      category,
      Map.take(params, ["name", "format", "color", "internal_description"]),
      form_ids(params),
      params["revision"]
    )
  end

  def save_service(actor, org, previous, params, data) do
    attrs = ServiceEditor.attributes(params)
    branch_id = if data.action == :settings, do: data.branch.id
    rows = ServiceEditor.staff_params(params, data.staff)

    scope =
      if data.action == :network_services do
        %{
          targets: AssignmentEditor.selected_branches(attrs, data, previous),
          staff_branches: Enum.map(rows, &id(&1["branch_id"]))
        }
      else
        %{branch_id: branch_id}
      end

    result = Ritmica.ServiceCheckout.save_service(actor, org, previous, attrs, scope, rows)

    case result do
      {:error, {:assignment_review, preview}} -> {:review, preview}
      other -> other
    end
  end

  def form_ids(params) do
    params["locations"] |> List.wrap() |> Enum.reject(&(&1 == "")) |> Enum.map(&id/1)
  end
end

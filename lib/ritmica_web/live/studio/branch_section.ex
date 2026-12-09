defmodule RitmicaWeb.StudioLive.BranchSection do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.StudioLive.Editor, only: [editor: 1, value: 3]

  import RitmicaWeb.AdminFields, only: [field: 1]
  alias Ritmica.{Organizations, Publication, SiteAddresses}
  alias Ritmica.Organizations.Branch

  embed_templates("branch_section.html")
  embed_templates("branch_fields.html")

  attr(:data, :map, required: true)
  attr(:context, :map, required: true)
  attr(:params, :map, required: true)
  attr(:mode, :atom, required: true)
  def section(assigns), do: branch_section(assigns)

  defp save_branch(actor, org, branch, params) do
    attrs = Map.take(params, ~w(name address time_zone logo_data phone description))

    if branch,
      do: Organizations.update_branch(actor, org, branch.id, attrs),
      else: Organizations.create_branch(actor, org, attrs)
  end

  defp save_branch_path(actor, org, branch, params) do
    Publication.update_branch_path(actor, org, branch.id, params["path"])
  end

  defp branch_path(data, branch_id) do
    Enum.find(data.branch_paths, &(&1.id == branch_id)) ||
      %{id: branch_id, path: "", first_published_at: nil, currently_published: false, url: nil}
  end
end

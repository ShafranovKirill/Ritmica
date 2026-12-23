defmodule RitmicaWeb.PublicationLive.PublicationRead do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  def link_options(catalog, key) do
    [
      {gettext("Любой"), ""}
      | catalog
        |> Enum.map(&Map.fetch!(&1, key))
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq_by(& &1.id)
        |> Enum.map(&{&1.name, &1.id})
    ]
  end

  alias Ritmica.Catalog
  alias Ritmica.Organizations
  alias Ritmica.Publication
  alias Ritmica.SiteAddresses
  alias Ritmica.Publication.BookingOptions
  alias RitmicaWeb.PublicationNavigation

  def load(actor, org, :staff, branch_id, form_id, workspace_branch_id) when is_integer(org) do
    with {:ok, organization} <- Publication.editor_organization(actor, org),
         true <- PublicationNavigation.enabled?(organization),
         {:ok, branches} <- Organizations.list_branches(actor, org),
         true <-
           is_nil(workspace_branch_id) || Enum.any?(branches, &(&1.id == workspace_branch_id)) do
      branch = Enum.find(branches, &(&1.id == branch_id)) || List.first(branches)
      editor = organization.role == :owner
      forms = if editor, do: result(Publication.list_forms(actor, org)) || [], else: []
      links = result(Publication.published_links(actor, org)) || []

      link_forms =
        if editor or is_nil(branch),
          do: links,
          else: Enum.filter(links, &(branch.id in &1.branch_ids))

      # Only auto-select an unambiguous draft explicitly bound to this location.
      matches =
        if branch, do: Enum.filter(forms, &(&1.content["branch_ids"] == [branch.id])), else: []

      form_id = if is_nil(form_id) and length(matches) == 1, do: hd(matches).id, else: form_id
      page = if editor, do: result(Publication.preview(actor, org, form_id))

      workspace_branch =
        PublicationNavigation.workspace_branch(branches, workspace_branch_id, page)

      branch =
        case page && page.content["branch_ids"] do
          [only] -> Enum.find(branches, &(&1.id == only))
          _ -> branch
        end

      selected_id = form_id || (page && page.id)

      published =
        if selected_id,
          do: Enum.find(link_forms, &(&1.id == selected_id)),
          else: List.first(link_forms)

      form_id = selected_id || (published && published.id)

      link_selection =
        if !editor && branch && published, do: %{"branch_id" => branch.id}, else: %{}

      catalog =
        case published && Catalog.public_catalog(organization.slug) do
          {:ok, catalog} ->
            Enum.filter(catalog.offerings, fn offer ->
              BookingOptions.branch?(published.content, offer.branch.id) &&
                BookingOptions.allows?(published.content, offer) &&
                (editor || (branch && offer.branch.id == branch.id))
            end)

          _ ->
            []
        end

      preview = if editor, do: result(Publication.preview_catalog(actor, org))
      scenario_catalog = if preview, do: preview.offerings, else: []

      preview =
        if page && preview,
          do: Ritmica.Publication.limit_catalog(preview, page.content),
          else: preview

      {:ok,
       %{
         org: organization,
         addresses:
           if(editor,
             do: result(SiteAddresses.owner_status(actor, org)) || [],
             else: []
           ),
         branches: branches,
         branch: branch,
         workspace_branch: workspace_branch,
         page: page,
         form_id: form_id,
         forms: if(editor, do: forms, else: link_forms),
         releases: Map.new(link_forms, &{&1.id, &1}),
         editor: editor && (is_nil(form_id) || !is_nil(page)),
         can_create: editor and not Enum.any?(forms, & &1.converted_workspace),
         published: published,
         link_selection: link_selection,
         catalog: catalog,
         groups: :group_classes in organization.enabled_blocks,
         preview: preview,
         scenario_catalog: scenario_catalog,
         release_check:
           if(page && preview,
             do: Publication.check_release(organization, page.content, preview.offerings)
           ),
         payment_policies:
           if(page && preview,
             do: Publication.prepayment_policies(org, page.content, preview.offerings),
             else: []
           ),
         services: link_options((preview && preview.offerings) || [], :service),
         performers: link_options((preview && preview.offerings) || [], :performer)
       }}
    end
  end

  def load(_, _, _, _, _, _), do: :error

  def result({:ok, page}), do: page
  def result(_), do: nil
end

defmodule RitmicaWeb.SiteLive.SiteReview do
  @moduledoc false

  alias Ritmica.{Publication, Workplace}
  alias Ritmica.Publication.PublishedForm

  def draft(org, page, catalog) do
    %{
      org: org,
      revision: page.revision,
      page: page,
      catalog: PublishedForm.limit_catalog(catalog, page.content),
      key: Workplace.random_token()
    }
  end

  def version(actor, org, page, id, catalog) do
    with {:ok, content} <- Publication.preview_version(actor, org, id, page.id),
         {:ok, %{versions: versions}} <- Publication.versions(actor, org, page.id),
         version when not is_nil(version) <- Enum.find(versions, &(&1.id == id)) do
      {:ok,
       %{
         org: org,
         form_id: page.id,
         current: page.version_id,
         id: id,
         number: version.number,
         release_url: version.release_url,
         content: content,
         catalog: PublishedForm.limit_catalog(catalog, content)
       }}
    end
  end

  def ready(%{org: org, revision: revision, page: page}, actor, org, revision, reason),
    do: Publication.mark_ready(actor, org, page.id, revision, reason)

  def ready(_, _, _, _, _), do: {:error, :publication_not_ready}

  def publish(%{org: org, revision: revision, key: key, page: page}, actor, org, revision) do
    expected = {:reviewed, page.version_id, page.primary_form_id, page.address}
    Publication.publish(actor, org, page.id, revision, key, expected)
  end

  def publish(_, _, _, _), do: {:error, :publication_not_ready}

  def rollback(%{org: org, form_id: form_id, current: current, id: id}, actor, org, id),
    do: Publication.rollback(actor, org, form_id, id, current)

  def rollback(_, _, _, _), do: {:error, :version_unavailable}
end

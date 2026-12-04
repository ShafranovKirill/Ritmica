defmodule RitmicaWeb.SiteLive.SiteReview do
  @moduledoc false

  alias Ritmica.{Publication, Workplace}

  def draft(org, page, catalog) do
    %{
      org: org,
      revision: page.revision,
      page: page,
      catalog: catalog,
      key: Workplace.random_token()
    }
  end

  def version(actor, org, id, catalog) do
    with {:ok, content} <- Publication.preview_version(actor, org, id) do
      {:ok, %{org: org, id: id, content: content, catalog: catalog}}
    end
  end

  def ready(%{org: org, revision: revision}, actor, org, revision, reason),
    do: Publication.mark_ready(actor, org, revision, reason)

  def ready(_, _, _, _, _), do: {:error, :publication_not_ready}

  def publish(%{org: org, revision: revision, key: key}, actor, org, revision),
    do: Publication.publish(actor, org, revision, key)

  def publish(_, _, _, _), do: {:error, :publication_not_ready}

  def rollback(%{org: org, id: id}, actor, org, id), do: Publication.rollback(actor, org, id)
  def rollback(_, _, _, _), do: {:error, :version_unavailable}
end

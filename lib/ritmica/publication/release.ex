defmodule Ritmica.Publication.Release do
  @moduledoc false
  alias Ritmica.Catalog
  alias Ritmica.Publication.{ConditionalPaths, IndividualScenario, PublishedForm, Media, Versions}

  def prepare(org, page) do
    with {:ok, content} <- Versions.release_content(page),
         :ok <- Media.validate(page.id, page.draft),
         :ok <- validate_release(org, page.draft),
         do: {:ok, content}
  end

  def validate_release(org, content) do
    with {:ok, catalog} <- Catalog.preview_catalog(org.id),
         offers = PublishedForm.limit_catalog(catalog, content).offerings,
         :ok <- ConditionalPaths.release(org, content, offers) do
      if ConditionalPaths.individual?(content) and IndividualScenario.active(content) do
        IndividualScenario.release(content, offers)
      else
        :ok
      end
    end
  end
end

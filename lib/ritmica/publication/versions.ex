defmodule Ritmica.Publication.Versions do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Publication.{LegacyTransition, Version}

  def list(page) do
    Repo.all(
      from(v in Version,
        where: v.form_id == ^page.id,
        order_by: [desc: v.number],
        select: map(v, [:id, :number, :inserted_at, :release_url, :release_actor_id])
      )
    )
    |> Ritmica.Publication.Relations.rows(
      :editor_versions,
      {:form, page.id},
      :publication_version
    )
  end

  def insert(actor, page, revision, key, url, content) do
    number =
      Repo.aggregate(from(v in Version, where: v.form_id == ^page.id), :max, :number) || 0

    Repo.insert(%Version{
      organization_id: page.organization_id,
      form_id: page.id,
      number: number + 1,
      schema_version: page.schema_version,
      content: content,
      draft_revision: revision,
      release_actor_id: actor,
      release_key: key,
      release_url: url
    })
  end

  defp previous(%{version_id: id}) when is_integer(id), do: Repo.get(Version, id)

  defp previous(page),
    do:
      Repo.one(
        from(v in Version, where: v.form_id == ^page.id, order_by: [desc: v.number], limit: 1)
      )

  defp booking_page?(page),
    do: match?(%Version{content: %{"booking_page" => true}}, previous(page))

  def release_content(page) do
    history = from(v in Version, where: v.form_id == ^page.id)

    cond do
      page.draft["form_type"] not in ~w(classic custom) and booking_page?(page) ->
        {:error, :invalid_publication}

      page.draft["form_type"] not in ~w(classic custom) ->
        if Repo.exists?(
             where(history, [v], fragment("? ->> 'legacy_booking_api' = 'true'", v.content))
           ) do
          {:error, :legacy_draft_needs_conversion}
        else
          {:ok, page.draft}
        end

      true ->
        previous = previous(page)

        with {:ok, draft} <- retain_page(previous, page.draft) do
          if previous && Ritmica.Publication.BookingOptions.previous_api?(previous.content) &&
               LegacyTransition.same_api?(previous.content, page.draft),
             do: {:ok, Map.put(draft, "legacy_booking_api", true)},
             else: {:ok, draft}
        end
    end
  end

  defp retain_page(%Version{content: %{"booking_page" => true} = old}, draft) do
    if old["branch_ids"] == draft["branch_ids"] and LegacyTransition.page_blockers(draft) == [],
      do: {:ok, Map.put(draft, "booking_page", true)},
      else: {:error, :invalid_publication}
  end

  defp retain_page(_, draft), do: {:ok, draft}

  def get_version(page, version_id),
    do: Access.found(Repo.get_by(Version, id: version_id, form_id: page.id))
end

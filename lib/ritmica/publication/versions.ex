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

  def release_content(page) do
    history = from(v in Version, where: v.form_id == ^page.id)

    cond do
      page.draft["form_type"] not in ~w(classic custom) ->
        if Repo.exists?(
             where(history, [v], fragment("? ->> 'legacy_booking_api' = 'true'", v.content))
           ) do
          {:error, :legacy_draft_needs_conversion}
        else
          {:ok, page.draft}
        end

      true ->
        previous =
          if page.version_id,
            do: Repo.get(Version, page.version_id),
            else: Repo.one(from(v in history, order_by: [desc: v.number], limit: 1))

        if previous && Ritmica.Publication.BookingOptions.previous_api?(previous.content) &&
             LegacyTransition.same_api?(previous.content, page.draft),
           do: {:ok, Map.put(page.draft, "legacy_booking_api", true)},
           else: {:ok, page.draft}
    end
  end

  def get_version(page, version_id),
    do: Access.found(Repo.get_by(Version, id: version_id, form_id: page.id))
end

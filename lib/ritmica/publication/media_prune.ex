defmodule Ritmica.Publication.MediaPrune do
  @moduledoc false
  use Oban.Worker, queue: :default, max_attempts: 3

  import Ecto.Query
  alias Ritmica.{OrganizationCleanup, Organizations, OrganizationStorage, Repo}
  alias Ritmica.Publication.{Page, Media}

  @impl true
  def perform(_job) do
    now = DateTime.utc_now()
    unattached = DateTime.add(now, -1, :day)
    attached = DateTime.add(now, -30, :day)

    query =
      from(m in Media,
        join: p in Page,
        on: p.id == m.form_id,
        where:
          (is_nil(m.attached_at) and m.inserted_at < ^unattached) or m.attached_at < ^attached,
        select: {p.organization_id, p.id, m.id}
      )

    legacy =
      if OrganizationStorage.legacy_routes?(),
        do: Enum.group_by(Repo.all(query), &elem(&1, 0)),
        else: %{}

    studios =
      Repo.all(
        from(r in "organization_routes",
          prefix: "platform",
          where: r.source == "studio",
          select: {r.organization_id, :studio}
        )
      )

    OrganizationCleanup.run(
      __MODULE__,
      Enum.concat(legacy, studios),
      fn
        org, :studio ->
          with {:ok, rows} <-
                 OrganizationStorage.run(org, fn ->
                   {:ok, Repo.all(from([_, p] in query, where: p.organization_id == ^org))}
                 end),
               do: prune_candidates(org, rows, unattached, attached)

        org, rows ->
          prune_candidates(org, rows, unattached, attached)
      end
    )
  end

  defp prune_candidates(org, candidates, unattached, attached) do
    Enum.reduce_while(candidates, {:ok, :done}, fn {^org, form, id}, _ ->
      result =
        OrganizationStorage.run(org, fn ->
          with {:ok, _} <- Organizations.lock(org) do
            draft = Repo.one(from(p in Page, where: p.id == ^form, select: p.draft))

            referenced =
              Enum.any?(Media.kinds(), &(get_in(draft, ["theme", "media", &1, "id"]) == id))

            unless referenced || Media.published_reference?(form, id) do
              Repo.delete_all(
                from(m in Media,
                  where: m.id == ^id,
                  where:
                    (is_nil(m.attached_at) and m.inserted_at < ^unattached) or
                      m.attached_at < ^attached
                )
              )
            end

            {:ok, :done}
          end
        end)

      case result do
        {:ok, _} -> {:cont, result}
        {:error, _} -> {:halt, result}
      end
    end)
  end
end

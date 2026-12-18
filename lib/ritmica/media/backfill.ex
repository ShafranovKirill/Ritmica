defmodule Ritmica.Media.Backfill do
  @moduledoc false

  use Oban.Worker, queue: :media, max_attempts: 3
  import Ecto.Query

  alias Ritmica.{Media, OrganizationStorage, Repo}
  alias Ritmica.Catalog.Performer
  alias Ritmica.Media.Storage

  @batch 50

  @impl true
  def perform(%Oban.Job{args: args}) do
    if Storage.configured?(), do: scan(args), else: :ok
  end

  defp scan(%{"org" => org} = args) do
    cursor = args["after"] || 0

    with {:ok, performers} <-
           OrganizationStorage.run(org, fn ->
             {:ok,
              Repo.all(
                from(p in Performer,
                  where:
                    p.organization_id == ^org and p.id > ^cursor and
                      like(p.photo_data, "data:image/%"),
                  order_by: p.id,
                  limit: @batch,
                  select: p.id
                )
              )}
           end),
         :ok <- enqueue_photos(org, performers) do
      if length(performers) == @batch do
        Oban.insert!(new(%{org: org, after: List.last(performers)}))
      end

      :ok
    end
  end

  defp scan(args) do
    cursor = args["after"] || 0

    orgs =
      Repo.all(
        from(r in "organization_routes",
          prefix: "platform",
          where: r.organization_id > ^cursor,
          order_by: r.organization_id,
          limit: @batch,
          select: r.organization_id
        )
      )

    for org <- orgs, do: Oban.insert!(new(%{org: org}))
    if length(orgs) == @batch, do: Oban.insert!(new(%{after: List.last(orgs)}))
    :ok
  end

  defp enqueue_photos(org, performers) do
    Enum.reduce_while(performers, :ok, fn performer_id, :ok ->
      case Media.queue_legacy(org, performer_id) do
        {:ok, _} -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end
end

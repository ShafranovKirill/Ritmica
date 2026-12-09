defmodule Ritmica.Undo.Prune do
  @moduledoc false
  use Oban.Worker, queue: :default
  import Ecto.Query

  alias Ritmica.{OrganizationStorage, Repo, Undo}

  @batch 100

  @impl true
  def perform(%Oban.Job{args: %{"after_organization_id" => last}}), do: prune_studios(last)

  def perform(_job) do
    Undo.prune_expired()
    prune_studios(0)
  end

  defp prune_studios(last) do
    ids =
      Repo.all(
        from(r in "organization_routes",
          prefix: "platform",
          where: r.source == "studio" and r.state == "active" and r.organization_id > ^last,
          order_by: r.organization_id,
          select: r.organization_id,
          limit: @batch
        )
      )

    Enum.each(ids, fn org ->
      OrganizationStorage.for_organization(org, fn context ->
        {:ok, Undo.prune_expired(OrganizationStorage.prefix(context))}
      end)
    end)

    if length(ids) == @batch do
      with {:ok, _} <- Oban.insert(new(%{after_organization_id: List.last(ids)})), do: :ok
    else
      :ok
    end
  end
end

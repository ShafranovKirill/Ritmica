defmodule Ritmica.Undo.Prune do
  @moduledoc false
  use Oban.Worker, queue: :default, max_attempts: 3
  import Ecto.Query

  alias Ritmica.{OrganizationCleanup, OrganizationStorage, Repo, Undo}

  @batch 100

  @impl true
  def perform(%Oban.Job{} = job) do
    prune_batch(Map.get(job.args || %{}, "after_organization_id", 0), job)
  end

  defp prune_batch(last, job) do
    ids =
      Repo.all(
        from(r in "organization_routes",
          prefix: "platform",
          where: r.organization_id > ^last,
          order_by: r.organization_id,
          select: r.organization_id,
          limit: @batch
        )
      )

    result =
      OrganizationCleanup.run(__MODULE__, Enum.map(ids, &{&1, nil}), fn org, _ ->
        OrganizationStorage.for_organization(org, fn context ->
          {:ok, Undo.prune_expired(context)}
        end)
      end)

    # A retry processes the same page. Its successor is only scheduled once this page is done.
    if length(ids) == @batch and (result == :ok or job.attempt >= job.max_attempts) do
      with {:ok, _} <- Oban.insert(new(%{after_organization_id: List.last(ids)})), do: result
    else
      result
    end
  end
end

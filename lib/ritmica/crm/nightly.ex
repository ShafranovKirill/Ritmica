defmodule Ritmica.CRM.Nightly do
  @moduledoc "Recalculate enabled segments with the current owner's scope."
  use Oban.Worker,
    queue: :analytics,
    max_attempts: 4,
    unique: [period: :infinity, states: :incomplete]

  import Ecto.Query
  alias Ritmica.{CRM, Repo}
  alias Ritmica.Identity.Membership

  @impl true
  def perform(%Oban.Job{args: %{"org" => org, "actor" => actor, "segment" => id}}) do
    case CRM.Segments.update(actor, org, id, :refresh) do
      {:ok, _} -> :ok
      {:error, reason} when reason in [:disabled, :forbidden, :not_found, :block_disabled] -> :ok
      error -> error
    end
  end

  def perform(%Oban.Job{args: %{"org" => org, "actor" => actor}}) do
    case CRM.segments(actor, org) do
      {:ok, segments} ->
        for s <- segments,
            s.enabled,
            do: Oban.insert!(new(%{org: org, actor: actor, segment: s.id}))

        :ok

      {:error, reason} when reason in [:forbidden, :not_found, :block_disabled] ->
        :ok

      error ->
        error
    end
  end

  def perform(%Oban.Job{args: args}) do
    cursor = args["after"] || 0

    owners =
      Repo.all(
        from(m in Membership,
          where: m.role == :owner and is_nil(m.revoked_at) and m.id > ^cursor,
          order_by: m.id,
          limit: 100,
          select: %{id: m.id, actor: m.account_id, org: m.organization_id}
        )
      )

    for owner <- owners, do: Oban.insert!(new(Map.take(owner, [:actor, :org])))
    if length(owners) == 100, do: Oban.insert!(new(%{after: List.last(owners).id}))
    :ok
  end
end

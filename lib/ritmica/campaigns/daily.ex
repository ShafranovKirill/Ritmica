defmodule Ritmica.Campaigns.Daily do
  @moduledoc "Fan out by current owner. A delayed job never backfills obsolete messages."
  use Oban.Worker,
    queue: :analytics,
    max_attempts: 4,
    unique: [period: :infinity, states: :incomplete]

  import Ecto.Query
  alias Ritmica.{Campaigns, Repo}
  alias Ritmica.CRM.Nightly.OwnerGrant

  @impl true
  def perform(%Oban.Job{args: %{"org" => org, "actor" => actor, "date" => date}}) do
    if date == Date.to_iso8601(Campaigns.Scenarios.today()) do
      case Campaigns.run_daily(actor, org) do
        {:ok, _} -> :ok
        {:error, reason} when reason in [:block_disabled, :forbidden, :not_found] -> :ok
        error -> error
      end
    else
      :ok
    end
  end

  def perform(%Oban.Job{args: args}) do
    cursor = args["after"] || 0
    date = args["date"] || Date.to_iso8601(Campaigns.Scenarios.today())

    owners =
      Repo.all(
        from(m in OwnerGrant,
          where: m.id > ^cursor and m.role == :owner and is_nil(m.revoked_at),
          order_by: m.id,
          limit: 100
        )
      )

    for owner <- owners,
        do: Oban.insert!(new(%{actor: owner.account_id, org: owner.organization_id, date: date}))

    if length(owners) == 100, do: Oban.insert!(new(%{after: List.last(owners).id, date: date}))
    :ok
  end
end

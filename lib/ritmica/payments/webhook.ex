defmodule Ritmica.Payments.Webhook do
  @moduledoc "Deduplicate provider events and schedule processing in the same transaction."
  alias Ritmica.Repo
  alias Ritmica.Payments.{Settings, Providers, Inbox, Jobs}

  def webhook(token, payload) do
    with {:ok, route} <- Settings.webhook_route(token),
         {:ok, event} <- Providers.adapter(route).event(payload) do
      Repo.transact(fn ->
        now = DateTime.utc_now()

        row =
          Map.merge(event, %{
            store_id: route.store_id,
            organization_id: route.organization_id,
            inserted_at: now,
            updated_at: now
          })

        case Repo.insert_all(Inbox, [row], on_conflict: :nothing, returning: [:id]) do
          {1, [inbox]} -> Jobs.enqueue(:inbox, inbox.id, route.organization_id, [])
          {0, []} -> {:ok, :duplicate}
        end
      end)
    end
  end
end

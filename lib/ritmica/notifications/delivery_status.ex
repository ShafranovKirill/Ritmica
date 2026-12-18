defmodule Ritmica.Notifications.DeliveryStatus do
  @moduledoc "Poll an existing provider operation without dispatching another message."
  def check(d, rule, save) do
    case Ritmica.Notifications.Adapter.delivery_status(
           rule.channel,
           rule.organization_id,
           d.provider_id
         ) do
      :delivered ->
        save.(d, :delivered, d.provider_id, :ok)

      :failed ->
        save.(d, :failed, d.provider_id, :ok)

      :unknown ->
        if DateTime.diff(DateTime.utc_now(), d.updated_at, :hour) < 24,
          do: {:ok, {:snooze, 300}},
          else: save.(d, :unknown, d.provider_id, :ok)
    end
  end
end

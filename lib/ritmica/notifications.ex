defmodule Ritmica.Notifications do
  @moduledoc "Transactional delivery intent and retry-safe processing of booking notifications."
  alias Ritmica.Notifications.Adapter
  defdelegate dispatch(channel, message), to: Adapter
  defdelegate campaign_channel_available?(org, channel), to: Adapter
  defdelegate delivery_status(channel, org, id), to: Adapter
  defdelegate send(channel, message), to: Adapter
  defdelegate status(channel, org, id), to: Adapter
  alias Ritmica.Notifications.{DeliveryAttempt, DeliveryIntent, DeliveryQueries, Rules}

  @callback send(atom(), map()) ::
              :unavailable
              | {:delivered, String.t()}
              | {:accepted, String.t()}
              | {:unknown, String.t() | nil}
              | {:temporary, String.t() | nil}
              | :failed
  @callback status(atom(), integer(), String.t()) :: :delivered | :failed | :unknown

  defdelegate refresh_reminders(previous, booking), to: DeliveryIntent
  defdelegate configure(actor, org, event, channel, enabled, lead_minutes \\ 1440), to: Rules
  defdelegate configure_channels(actor, org, event, attrs, lead), to: Rules
  defdelegate transport_status(actor, org), to: Rules
  defdelegate list_rules(actor, org), to: Rules
  defdelegate list_deliveries(actor, org), to: DeliveryQueries
  defdelegate delivery_overview(actor, org, filters), to: DeliveryQueries
  defdelegate record(event, booking), to: DeliveryIntent
  defdelegate process(org, id), to: DeliveryAttempt
  defdelegate campaign_enabled?(org, channel), to: Rules
end

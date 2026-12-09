defmodule Ritmica.Notifications do
  @moduledoc "Transactional delivery intent and retry-safe processing of booking notifications."
  alias Ritmica.Channels.SMSAero
  alias Ritmica.Notifications.{DeliveryAttempt, DeliveryIntent, DeliveryQueries, Rules}

  @callback send(atom(), map()) ::
              :unavailable
              | {:delivered, String.t()}
              | {:accepted, String.t()}
              | {:unknown, String.t() | nil}
              | {:temporary, String.t() | nil}
              | :failed
  @callback status(atom(), integer(), String.t()) :: :delivered | :failed | :unknown

  defdelegate delegate(actor, org, admin, enabled), to: Rules
  defdelegate configure(actor, org, event, channel, enabled, lead_minutes \\ 1440), to: Rules
  defdelegate configure_channels(actor, org, event, attrs, lead), to: Rules
  defdelegate email_transport_status(actor, org), to: Rules
  defdelegate list_rules(actor, org), to: Rules
  defdelegate list_deliveries(actor, org), to: DeliveryQueries
  defdelegate delivery_overview(actor, org, filters), to: DeliveryQueries
  defdelegate record(event, booking), to: DeliveryIntent
  defdelegate process(id), to: DeliveryAttempt

  @doc false
  def dispatch(:email, %{to: address, subject: subject, text: text, html: html, key: key}),
    do: Ritmica.Mail.deliver(key, address, subject, text, html)

  def dispatch(channel, message), do: adapter().send(channel, message)

  @doc false
  def campaign_channel_available?(org, channel) do
    case adapter() do
      __MODULE__ -> channel == :sms and SMSAero.configured?(org)
      custom -> Code.ensure_loaded?(custom) and function_exported?(custom, :send, 2)
    end
  end

  @doc false
  def delivery_status(channel, org, id), do: adapter().status(channel, org, id)

  defp adapter, do: Application.get_env(:ritmica, :notification_adapter, __MODULE__)

  @doc false
  def send(:push, _), do: :unavailable

  def send(:sms, %{organization_id: org, phone: phone} = message) when is_binary(phone) do
    case SMSAero.send(org, phone, sms_text(message)) do
      {:ok, id} -> {:accepted, id}
      {:error, :provider_not_configured} -> :unavailable
      {:error, :rejected} -> :failed
      {:error, _} -> {:unknown, nil}
    end
  end

  def send(:sms, _), do: :unavailable

  @doc false
  def status(:sms, org, id), do: SMSAero.status(org, id)
  def status(_, _, _), do: :unknown

  defp sms_text(%{event: event, body: body}) when event in [:campaign, :waitlist], do: body

  defp sms_text(%{event: :repeat_visit, service: service}),
    do: "Ritmica. Приглашаем вас записаться снова на услугу «#{service}»."

  defp sms_text(message) do
    action =
      case message.event do
        :confirmed -> "Запись подтверждена"
        :reminder -> "Напоминание о визите"
        :rescheduled -> "Запись перенесена"
        :cancelled -> "Запись отменена"
        :refund_started -> "Возврат оплаты начат"
        :refund_completed -> "Возврат оплаты завершён"
      end

    "Ritmica. " <>
      action <>
      ". " <>
      (message.service || "") <>
      " " <>
      Calendar.strftime(message.starts_at, "%d.%m.%Y %H:%M")
  end

  defmodule Worker do
    use Oban.Worker, queue: :notifications

    @impl Oban.Worker
    def timeout(_job), do: :timer.seconds(15)

    @impl Oban.Worker
    def perform(%Oban.Job{
          args: %{"version" => 1, "organization_id" => org, "delivery_id" => id}
        }),
        do: Ritmica.Notifications.DeliveryAttempt.process(org, id)

    def perform(%Oban.Job{args: %{"delivery_id" => id}}),
      do: Ritmica.Notifications.DeliveryAttempt.process(id)
  end
end

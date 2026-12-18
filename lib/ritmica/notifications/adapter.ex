defmodule Ritmica.Notifications.Adapter do
  @moduledoc "Route mail via its durable key and other channels via the configured transport."
  alias Ritmica.Channels.SMSAero
  @doc false
  def dispatch(:email, %{to: address, subject: subject, text: text, html: html, key: key}),
    do: Ritmica.Mail.deliver(key, address, subject, text, html)

  def dispatch(channel, message), do: adapter().send(channel, message)

  @doc false
  def campaign_channel_available?(org, channel) do
    case adapter() do
      default when default in [__MODULE__, Ritmica.Notifications] ->
        channel == :sms and Ritmica.Channels.SMS.configured?(org)

      custom ->
        Code.ensure_loaded?(custom) and function_exported?(custom, :send, 2)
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
end

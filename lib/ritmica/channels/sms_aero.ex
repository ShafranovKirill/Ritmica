defmodule Ritmica.Channels.SMSAero do
  @moduledoc false
  alias Ritmica.ProviderJSON, as: HTTP

  def configured?(org) do
    case settings(org) do
      %{login: login, api_key: key, sign: sign} ->
        Enum.all?([login, key, sign], &(is_binary(&1) and &1 != ""))

      _ ->
        false
    end
  end

  def send(org, phone, text) do
    case settings(org) do
      %{login: login, api_key: key, sign: sign} ->
        fields = %{number: String.trim_leading(phone, "+"), sign: sign, text: text}

        case HTTP.post("https://gate.smsaero.ru/v2/sms/send", fields, [HTTP.basic(login, key)]) do
          {:ok, %{"success" => true, "data" => data}} -> message_id(data)
          {:ok, %{"success" => false}} -> {:error, :rejected}
          {:ok, _} -> {:error, :provider_unavailable}
          error -> error
        end

      _ ->
        {:error, :provider_not_configured}
    end
  end

  def status(org, id) do
    case settings(org) do
      %{login: login, api_key: key} ->
        case HTTP.post("https://gate.smsaero.ru/v2/sms/status", %{id: id}, [
               HTTP.basic(login, key)
             ]) do
          {:ok, %{"success" => true, "data" => %{"status" => 1}}} ->
            :delivered

          {:ok, %{"success" => true, "data" => %{"status" => status}}} when status in [2, 6] ->
            :failed

          _ ->
            :unknown
        end

      _ ->
        :unknown
    end
  end

  defp settings(org) do
    configurations = Application.get_env(:ritmica, :channel_providers, %{})
    get_in(configurations, [org, :sms]) || get_in(configurations, [:default, :sms])
  end

  defp message_id([%{"id" => id}]) when is_integer(id), do: {:ok, Integer.to_string(id)}
  defp message_id(%{"id" => id}) when is_integer(id), do: {:ok, Integer.to_string(id)}
  defp message_id(_), do: {:error, :provider_unavailable}
end

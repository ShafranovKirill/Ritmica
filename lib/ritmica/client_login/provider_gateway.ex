defmodule Ritmica.ClientLogin.ProviderGateway do
  @moduledoc false
  alias Ritmica.ClientLogin.Providers

  def start(provider, org, state, phone, code),
    do: adapter().start(provider, org, state, phone, code)

  def verify(provider, org, provider_data, proof),
    do: adapter().verify(provider, org, provider_data, proof)

  def configured?(_, "email"), do: Ritmica.Mail.configured?()

  def configured?(org, method) when method in ~w(sms call vk telegram) do
    case adapter() do
      Providers ->
        Providers.configured?(org, String.to_existing_atom(method))

      adapter ->
        if function_exported?(adapter, :configured?, 2),
          do: adapter.configured?(org, String.to_existing_atom(method)),
          else: true
    end
  end

  defp adapter, do: Application.get_env(:ritmica, :client_login_adapter, Providers)
end

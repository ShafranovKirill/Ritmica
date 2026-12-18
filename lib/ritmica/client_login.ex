defmodule Ritmica.ClientLogin do
  @moduledoc "Short-lived browser flows and one-time provider attempts for the public booking form."

  alias Ritmica.ClientLogin.{Attempts, ProviderGateway, Session}

  defdelegate begin(slug, attrs), to: Session
  defdelegate status(slug, token), to: Session
  defdelegate with_version(slug, token, fun), to: Session
  defdelegate with_flow(slug, token, callback, mode \\ :active), to: Session
  defdelegate rotate_client_session(flow, account, purpose, method \\ :email), to: Session
  defdelegate start(slug, token, provider, attrs), to: Attempts
  defdelegate verify(slug, token, provider, state, proof), to: Attempts
  defdelegate launch(ticket), to: Attempts
  defdelegate oauth_callback(provider, token, proof), to: Attempts
  defdelegate configured?(org, method), to: ProviderGateway
end

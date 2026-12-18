defmodule Ritmica.Signing do
  @moduledoc false
  def sign(salt, data), do: Phoenix.Token.sign(secret(), salt, data)

  def verify(salt, token, max_age: age),
    do: Phoenix.Token.verify(secret(), salt, token, max_age: age)

  def mac(data), do: :crypto.mac(:hmac, :sha256, secret(), data)

  defp secret, do: Application.fetch_env!(:ritmica, :signing_config).(:secret_key_base)
end

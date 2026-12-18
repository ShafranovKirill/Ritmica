defmodule Ritmica.SecretDigest do
  @moduledoc false

  def configured?, do: is_binary(secret()) and byte_size(secret()) >= 32

  def digest(context, value) do
    :crypto.mac(:hmac, :sha256, secret(), [context, <<0>>, value])
  end

  defp secret, do: Application.get_env(:ritmica, :email_secret)
end

defmodule Ritmica.SealedPayload do
  @moduledoc false
  alias Ritmica.SecretDigest

  def seal(context, value) do
    nonce = :crypto.strong_rand_bytes(12)
    key = SecretDigest.digest("encryption", context)

    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, value, context, true)

    nonce <> tag <> ciphertext
  end

  def open(context, <<nonce::binary-12, tag::binary-16, ciphertext::binary>>) do
    if SecretDigest.configured?() do
      key = SecretDigest.digest("encryption", context)

      case :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, ciphertext, context, tag, false) do
        :error -> {:error, :invalid_payload}
        plaintext -> {:ok, plaintext}
      end
    else
      {:error, :invalid_payload}
    end
  end

  def open(_, _), do: {:error, :invalid_payload}
end

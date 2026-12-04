defmodule Ritmica.ProviderTokenTest do
  use ExUnit.Case, async: true

  alias Ritmica.ClientLogin.Providers

  test "Telegram ID token checks the signing key, issuer, audience, expiry and per-attempt nonce" do
    private = :public_key.generate_key({:rsa, 2048, 65_537})
    {:RSAPrivateKey, _, modulus, exponent, _, _, _, _, _, _, _} = private

    keys = [
      %{
        "kty" => "RSA",
        "kid" => "fixture",
        "n" => encode_int(modulus),
        "e" => encode_int(exponent)
      }
    ]

    now = System.system_time(:second)

    claims = %{
      "iss" => "https://oauth.telegram.org",
      "aud" => "12345",
      "sub" => "fixture-user",
      "iat" => now,
      "exp" => now + 60,
      "nonce" => "this-attempt"
    }

    token = token(private, claims)
    assert {:ok, ^claims} = Providers.verify_telegram_token(token, keys, "12345", "this-attempt")

    assert {:error, :invalid_proof} =
             Providers.verify_telegram_token(token, keys, "12345", "other-attempt")

    assert {:error, :invalid_proof} =
             Providers.verify_telegram_token(token, keys, "54321", "this-attempt")

    assert {:error, :invalid_proof} =
             Providers.verify_telegram_token(token, [], "12345", "this-attempt")

    for {field, bad} <- [{"exp", now - 1}, {"iss", "https://wrong.example"}, {"iat", now + 3600}] do
      wrong = token(private, Map.put(claims, field, bad))

      assert {:error, :invalid_proof} =
               Providers.verify_telegram_token(wrong, keys, "12345", "this-attempt")
    end

    [header, payload, _] = String.split(token, ".")
    forged = header <> "." <> payload <> "." <> encode("invalid signature")

    assert {:error, :invalid_proof} =
             Providers.verify_telegram_token(forged, keys, "12345", "this-attempt")
  end

  defp token(private, claims) do
    header = %{"alg" => "RS256", "kid" => "fixture"} |> Jason.encode!() |> encode()
    payload = claims |> Jason.encode!() |> encode()
    unsigned = header <> "." <> payload
    unsigned <> "." <> encode(:public_key.sign(unsigned, :sha256, private))
  end

  defp encode_int(n), do: encode(:binary.encode_unsigned(n))
  defp encode(binary), do: Base.url_encode64(binary, padding: false)
end

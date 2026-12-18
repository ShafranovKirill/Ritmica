defmodule Ritmica.ClientLogin.Providers do
  @moduledoc "Server-side CallCheck, SMS Aero, VK ID OAuth and Telegram OIDC adapters."

  alias Ritmica.Channels.{HTTP, SMSAero}
  alias Ritmica.Tokens
  alias Ritmica.Publication

  @telegram "https://oauth.telegram.org"
  @vk "https://id.vk.com"

  @callback start(atom(), struct(), String.t(), String.t() | nil, String.t() | nil) ::
              {:ok, map(), map()} | {:error, atom()}
  @callback verify(atom(), struct(), map(), map()) ::
              {:ok, map() | :confirmed} | {:error, atom()}

  def configured?(org, :sms), do: SMSAero.configured?(org)
  def configured?(org, :call), do: present?(settings(org, :call), :api_id)
  def configured?(org, :vk), do: present?(settings(org, :vk), :client_id)

  def configured?(org, :telegram) do
    config = settings(org, :telegram)
    present?(config, :client_id) and present?(config, :client_secret)
  end

  defp present?(config, key) do
    case config && config[key] do
      value when is_binary(value) -> String.trim(value) != ""
      _ -> false
    end
  end

  def start(:sms, org, _state, phone, code) do
    case SMSAero.send(org.id, phone, "Код входа Ritmica: " <> code) do
      {:ok, id} -> {:ok, %{"id" => id}, %{action: "enter_code"}}
      error -> error
    end
  end

  def start(:call, org, _, phone, _) do
    with %{api_id: key} <- settings(org.id, :call),
         {:ok, %{"status" => "OK", "check_id" => id, "call_phone" => number} = response} <-
           HTTP.post("https://sms.ru/callcheck/add", %{
             api_id: key,
             phone: String.trim_leading(phone, "+"),
             json: 1
           }) do
      numbers = [number, response["call_phone2"]] |> Enum.filter(&is_binary/1)
      {:ok, %{"id" => id}, %{action: "call", numbers: numbers}}
    else
      nil -> {:error, :provider_not_configured}
      {:error, _} = error -> error
      _ -> {:error, :rejected}
    end
  end

  def start(provider, org, state, _, _) when provider in [:vk, :telegram] do
    case settings(org.id, provider) do
      %{client_id: client_id} ->
        verifier = Tokens.generate()
        redirect_uri = callback_url(provider)
        challenge = verifier |> Tokens.hash() |> Base.url_encode64(padding: false)
        nonce = Tokens.generate()

        params = %{
          client_id: client_id,
          state: state,
          redirect_uri: redirect_uri,
          response_type: "code",
          code_challenge: challenge,
          code_challenge_method: "S256"
        }

        {endpoint, params} =
          case provider do
            :vk ->
              {@vk <> "/authorize", Map.put(params, :scope, "phone")}

            :telegram ->
              {@telegram <> "/auth",
               Map.merge(params, %{scope: "openid profile phone", nonce: nonce})}
          end

        private = %{
          "state" => state,
          "verifier" => verifier,
          "nonce" => nonce,
          "redirect_uri" => redirect_uri,
          "client_id" => client_id
        }

        {:ok, private,
         %{action: "redirect", authorization_url: endpoint <> "?" <> URI.encode_query(params)}}

      _ ->
        {:error, :provider_not_configured}
    end
  end

  def verify(:call, org, %{"id" => id}, _) do
    with %{api_id: key} <- settings(org.id, :call),
         {:ok, %{"status" => "OK", "check_status" => status}} <-
           HTTP.post("https://sms.ru/callcheck/status", %{api_id: key, check_id: id, json: 1}) do
      case to_string(status) do
        "400" -> {:error, :pending}
        "401" -> {:ok, :confirmed}
        "402" -> {:error, :expired}
        _ -> {:error, :provider_unavailable}
      end
    else
      _ -> {:error, :provider_unavailable}
    end
  end

  def verify(:vk, org, private, %{"code" => code, "device_id" => device})
      when is_binary(code) and byte_size(code) in 1..4096 and
             is_binary(device) and byte_size(device) in 1..512 do
    state = private["state"]
    client_id = private["client_id"]

    with %{client_id: ^client_id} = config <- settings(org.id, :vk),
         params =
           token_params(private, code)
           |> Map.drop([:code])
           |> Map.merge(%{state: state, device_id: device}),
         {:ok, %{"access_token" => access, "user_id" => subject, "state" => ^state}} <-
           HTTP.post(@vk <> "/oauth2/auth?" <> URI.encode_query(params), %{code: code}),
         {:ok, %{"user" => %{"user_id" => profile_id} = profile}} <-
           HTTP.post(@vk <> "/oauth2/user_info?" <> URI.encode_query(%{client_id: client_id}), %{
             access_token: access
           }),
         id when is_binary(id) <- subject_id(subject),
         ^id <- subject_id(profile_id) do
      name =
        Enum.join(Enum.filter([profile["first_name"], profile["last_name"]], &is_binary/1), " ")

      # Use app-specific policy until the studio validates what VK actually returns.
      phone = if config[:trust_phone], do: international(profile["phone"])
      {:ok, %{subject: "#{client_id}:#{id}", name: name, verified_phone: phone}}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_proof}
    end
  end

  def verify(:telegram, org, private, %{"code" => code})
      when is_binary(code) and byte_size(code) in 1..4096 do
    client_id = private["client_id"]

    with %{client_id: ^client_id, client_secret: secret} <- settings(org.id, :telegram),
         {:ok, %{"id_token" => token}} <-
           HTTP.post(@telegram <> "/token", token_params(private, code), [
             HTTP.basic(client_id, secret)
           ]),
         {:ok, %{"keys" => keys}} <- HTTP.get(@telegram <> "/.well-known/jwks.json"),
         {:ok, claims} <- verify_telegram_token(token, keys, client_id, private["nonce"]) do
      phone =
        if claims["phone_number_verified"] == true, do: international(claims["phone_number"])

      {:ok,
       %{subject: "#{client_id}:" <> claims["sub"], name: claims["name"], verified_phone: phone}}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_proof}
    end
  end

  def verify(_, _, _, _), do: {:error, :invalid_proof}

  @doc false
  def verify_telegram_token(token, keys, client_id, nonce)
      when is_binary(token) and byte_size(token) <= 16_384 and is_list(keys) do
    now = System.system_time(:second)

    with [h, p, s] <- String.split(token, ".", parts: 4),
         {:ok, %{"alg" => "RS256", "kid" => kid}} when is_binary(kid) <- decode_json(h),
         %{"n" => n, "e" => e} <- Enum.find(keys, &match?(%{"kty" => "RSA", "kid" => ^kid}, &1)),
         {:ok, modulus} <- Base.url_decode64(n, padding: false),
         {:ok, exponent} <- Base.url_decode64(e, padding: false),
         {:ok, signature} <- Base.url_decode64(s, padding: false),
         key =
           {:RSAPublicKey, :binary.decode_unsigned(modulus), :binary.decode_unsigned(exponent)},
         true <- :public_key.verify(h <> "." <> p, :sha256, signature, key),
         {:ok,
          %{
            "iss" => @telegram,
            "aud" => ^client_id,
            "sub" => subject,
            "exp" => exp,
            "iat" => issued,
            "nonce" => ^nonce
          } = claims} <- decode_json(p),
         true <-
           is_binary(subject) and subject != "" and is_integer(exp) and exp > now and
             is_integer(issued) and issued <= now + 60 do
      {:ok, claims}
    else
      _ -> {:error, :invalid_proof}
    end
  end

  def verify_telegram_token(_, _, _, _), do: {:error, :invalid_proof}

  defp token_params(private, code) do
    %{
      grant_type: "authorization_code",
      code: code,
      redirect_uri: private["redirect_uri"],
      client_id: private["client_id"],
      code_verifier: private["verifier"]
    }
  end

  defp decode_json(value) do
    with {:ok, value} <- Base.url_decode64(value, padding: false), do: Jason.decode(value)
  end

  defp international(phone) when is_binary(phone) do
    "+" <> String.trim_leading(phone, "+")
  end

  defp international(_), do: nil

  defp subject_id(id) when is_integer(id) and id > 0, do: Integer.to_string(id)
  defp subject_id(id) when is_binary(id) and byte_size(id) in 1..100, do: id
  defp subject_id(_), do: nil

  defp settings(org, provider) do
    configs = Application.get_env(:ritmica, :channel_providers, %{})
    get_in(configs, [org, provider]) || get_in(configs, [:default, provider])
  end

  defp callback_url(provider),
    do: Publication.base_url() <> "/client-login/" <> Atom.to_string(provider)
end

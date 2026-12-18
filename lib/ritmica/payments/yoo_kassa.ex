defmodule Ritmica.Payments.YooKassa do
  @moduledoc false
  @behaviour Ritmica.Payments.Provider

  alias Ritmica.ProviderJSON, as: HTTP

  @url "https://api.yookassa.ru/v3/"
  @paths %{payment: "payments", refund: "refunds", receipt: "receipts"}
  @events %{
    "payment.succeeded" => :payment,
    "payment.canceled" => :payment,
    "payment.waiting_for_capture" => :payment,
    "refund.succeeded" => :refund
  }

  @impl true
  def create(kind, store, reference, payload) do
    with {:ok, auth} <- auth(store) do
      http = Application.get_env(:ritmica, :yookassa_http, HTTP)
      http.post_json(@url <> @paths[kind], payload, [auth, {"idempotence-key", reference}])
    end
  end

  @impl true
  def fetch(kind, store, id) do
    with true <- valid_id?(id),
         {:ok, auth} <- auth(store) do
      HTTP.get(@url <> @paths[kind] <> "/" <> id, [auth])
    else
      false -> {:error, :invalid_provider_id}
      error -> error
    end
  end

  @impl true
  def event(%{"type" => "notification", "event" => event, "object" => %{"id" => id}}) do
    if @events[event] && valid_id?(id) do
      {:ok,
       %{
         kind: @events[event],
         external_id: id,
         event: event
       }}
    else
      {:error, :invalid_event}
    end
  end

  def event(_), do: {:error, :invalid_event}

  def amount(minor, "RUB") do
    value =
      Integer.to_string(div(minor, 100)) <>
        "." <> String.pad_leading(Integer.to_string(rem(minor, 100)), 2, "0")

    %{"value" => value, "currency" => "RUB"}
  end

  def matches_amount?(%{"value" => value, "currency" => "RUB"}, minor, "RUB")
      when is_binary(value) and byte_size(value) <= 24 do
    case String.split(value, ".") do
      [whole, fraction] when byte_size(fraction) == 2 ->
        Regex.match?(~r/\A[0-9]+\z/, whole) and Regex.match?(~r/\A[0-9]{2}\z/, fraction) and
          String.to_integer(whole) * 100 + String.to_integer(fraction) == minor

      _ ->
        false
    end
  end

  def matches_amount?(_, _, _), do: false

  def valid_id?(id) when is_binary(id), do: Regex.match?(~r/\A[a-zA-Z0-9_-]{1,100}\z/, id)
  def valid_id?(_), do: false

  def verify_shop(account, key, mode) do
    http = Application.get_env(:ritmica, :yookassa_merchant_http, HTTP)

    case http.get(@url <> "me", [HTTP.basic(account, key)]) do
      {:ok, %{"account_id" => ^account, "status" => "enabled", "test" => test}}
      when is_boolean(test) ->
        if test == (mode == :test), do: :ok, else: {:error, :shop_mode_mismatch}

      {:error, :provider_unavailable} ->
        {:error, :provider_unavailable}

      _ ->
        {:error, :invalid_shop_credentials}
    end
  end

  def seal_key(store, key), do: Ritmica.SealedPayload.seal(key_context(store), key)

  def secret(%{encrypted_key: encrypted} = store) when is_binary(encrypted) do
    Ritmica.SealedPayload.open(key_context(store), encrypted)
  end

  def secret(%{secret_ref: ref}) when is_binary(ref) do
    case System.get_env(ref) do
      nil -> {:error, :provider_not_configured}
      "" -> {:error, :provider_not_configured}
      secret -> {:ok, secret}
    end
  end

  defp key_context(store),
    do: "yookassa:#{store.organization_id}:#{store.account_ref}:#{store.mode}"

  defp auth(store) do
    with {:ok, key} <- secret(store), do: {:ok, HTTP.basic(store.account_ref, key)}
  end
end

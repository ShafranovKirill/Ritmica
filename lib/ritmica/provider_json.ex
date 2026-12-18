defmodule Ritmica.ProviderJSON do
  @moduledoc "Form and JSON requests for providers returning a JSON object."

  def get(url), do: request(:get, {String.to_charlist(url), []})

  def post(url, fields, headers \\ []) do
    headers = encode_headers(headers)
    body = URI.encode_query(fields)

    request(
      :post,
      {String.to_charlist(url), headers, ~c"application/x-www-form-urlencoded", body}
    )
  end

  def get(url, headers), do: request(:get, {to_charlist(url), encode_headers(headers)})

  def post_json(url, data, headers) do
    request(
      :post,
      {to_charlist(url), encode_headers(headers), ~c"application/json", Jason.encode!(data)}
    )
  end

  defp encode_headers(headers) do
    Enum.map(headers, fn {key, value} -> {to_charlist(key), to_charlist(value)} end)
  end

  def basic(login, password),
    do: {"authorization", "Basic " <> Base.encode64(login <> ":" <> password)}

  defp request(method, request) do
    case Ritmica.ProviderTransport.request(method, request) do
      {:ok, {{_, status, _}, _, body}} when status in 200..299 and byte_size(body) <= 262_144 ->
        case Jason.decode(body) do
          {:ok, %{} = data} -> {:ok, data}
          _ -> {:error, :provider_unavailable}
        end

      {:ok, {{_, status, _}, _, _}} when status in 400..499 and status not in [408, 429] ->
        {:error, :rejected}

      _ ->
        {:error, :provider_unavailable}
    end
  end
end

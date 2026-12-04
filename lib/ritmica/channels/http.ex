defmodule Ritmica.Channels.HTTP do
  @moduledoc false

  def get(url), do: request(:get, {String.to_charlist(url), []})

  def post(url, fields, headers \\ []) do
    headers = Enum.map(headers, fn {key, value} -> {to_charlist(key), to_charlist(value)} end)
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

  def raw_post(url, content_type, body, headers, options \\ []) do
    limit = Keyword.get(options, :max_bytes, 262_144)
    request = {to_charlist(url), encode_headers(headers), to_charlist(content_type), body}

    case :httpc.request(:post, request, http_options(), body_format: :binary) do
      {:ok, {{_, status, _}, response_headers, body}} when byte_size(body) <= limit ->
        {:ok, {status, response_headers, body}}

      _ ->
        {:error, :provider_unavailable}
    end
  end

  defp encode_headers(headers) do
    Enum.map(headers, fn {key, value} -> {to_charlist(key), to_charlist(value)} end)
  end

  def basic(login, password),
    do: {"authorization", "Basic " <> Base.encode64(login <> ":" <> password)}

  defp request(method, request) do
    case :httpc.request(method, request, http_options(), body_format: :binary) do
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

  defp http_options do
    [
      autoredirect: false,
      connect_timeout: 2_000,
      timeout: 4_000,
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]
  end
end

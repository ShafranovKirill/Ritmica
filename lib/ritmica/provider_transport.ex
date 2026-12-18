defmodule Ritmica.ProviderTransport do
  @moduledoc "Bounded outbound provider requests with verified TLS and redirects disabled."

  def request(method, request) do
    :httpc.request(method, request, http_options(), body_format: :binary)
  end

  def raw_post(url, content_type, body, headers, options \\ []) do
    limit = Keyword.get(options, :max_bytes, 262_144)
    request = {to_charlist(url), encode_headers(headers), to_charlist(content_type), body}

    case request(:post, request) do
      {:ok, {{_, status, _}, response_headers, body}} when byte_size(body) <= limit ->
        {:ok, {status, response_headers, body}}

      _ ->
        {:error, :provider_unavailable}
    end
  end

  defp encode_headers(headers) do
    Enum.map(headers, fn {key, value} -> {to_charlist(key), to_charlist(value)} end)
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

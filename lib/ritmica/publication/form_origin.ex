defmodule Ritmica.Publication.FormOrigin do
  @moduledoc "Request host and embedding origin validation without loading form versions."
  def normalize_origin(value) when is_binary(value) do
    if String.valid?(value) do
      value = String.trim(value)

      with true <- safe_url?(value),
           {:ok, %URI{path: nil, query: nil, fragment: nil}} <- URI.new(value) do
        origin_of(value)
      else
        _ -> nil
      end
    end
  end

  def normalize_origin(_), do: nil

  def origin_of(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil, port: port}} when is_binary(host) ->
        labels = String.split(host, ".")

        dns_name? =
          byte_size(host) <= 253 and
            Enum.all?(
              labels,
              &(byte_size(&1) <= 63 and Regex.match?(~r/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/i, &1))
            )

        if dns_name? and (is_nil(port) or port in 1..65_535) do
          "https://" <> String.downcase(host) <> if(port in [nil, 443], do: "", else: ":#{port}")
        end

      _ ->
        nil
    end
  end

  def safe_url?(url), do: not Regex.match?(~r/[\s\\\x00-\x1f\x7f]/u, url)
end

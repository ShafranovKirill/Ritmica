defmodule Ritmica.Media.S3 do
  @moduledoc "Private S3-compatible object storage using AWS Signature Version 4."

  @upload_expires 900
  @download_expires 900
  @request_timeout 15_000

  def configured?, do: is_map(config())

  def upload_url(key, mime_type, size) do
    with {:ok, url} <-
           sign(:put, key, true,
             headers: [{"content-type", mime_type}, {"content-length", Integer.to_string(size)}],
             expires_in: @upload_expires
           ) do
      # The browser adds Content-Length automatically for the File request body.
      {:ok, %{url: url, headers: %{"content-type" => mime_type}}}
    end
  end

  def get_url(key), do: sign(:get, key, true, expires_in: @download_expires)

  def head(key, timeout \\ @request_timeout) do
    with {:ok, {headers, _}} <- request(:head, key, [], nil, timeout),
         {size, ""} <- Integer.parse(headers["content-length"] || ""),
         etag when is_binary(etag) <- headers["etag"] do
      {:ok, %{size: size, mime_type: headers["content-type"], etag: etag}}
    else
      {:error, _} = error -> error
      _ -> {:error, :storage_invalid_response}
    end
  end

  def copy(source, destination, etag, timeout \\ @request_timeout) do
    with %{bucket: bucket} <- config(),
         headers = [
           {"x-amz-copy-source", "/#{bucket}/#{source}"},
           {"x-amz-copy-source-if-match", etag}
         ],
         {:ok, {_, body}} <- request(:put, destination, headers, "", timeout),
         true <- String.contains?(body, "<CopyObjectResult") do
      :ok
    else
      nil -> {:error, :storage_not_configured}
      {:error, _} = error -> error
      _ -> {:error, :storage_invalid_response}
    end
  end

  def get(key, timeout \\ @request_timeout) do
    with {:ok, {_, body}} <- request(:get, key, [], nil, timeout), do: {:ok, body}
  end

  def put(key, bytes, mime_type, timeout \\ @request_timeout) do
    with {:ok, _} <- request(:put, key, [{"content-type", mime_type}], bytes, timeout), do: :ok
  end

  def delete(key, timeout \\ @request_timeout) do
    case request(:delete, key, [], nil, timeout) do
      {:ok, _} -> :ok
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  def check_bucket(timeout) do
    case request(:head, nil, [], nil, timeout) do
      {:ok, _} -> :ok
      _ -> {:error, :storage_unavailable}
    end
  end

  @doc "Local provisioning only. Production buckets and CORS are provisioned independently."
  def ensure_bucket do
    case request(:head, nil) do
      {:ok, _} ->
        :ok

      {:error, :not_found} ->
        with {:ok, _} <- request(:put, nil, [], ""), do: :ok

      error ->
        error
    end
  end

  defp request(method, key, headers \\ [], body \\ nil, timeout \\ @request_timeout) do
    with {:ok, url} <- sign(method, key, false, headers: headers, expires_in: 60) do
      request =
        if method == :put do
          type =
            List.keyfind(headers, "content-type", 0, {"content-type", "application/octet-stream"})

          {to_charlist(url), encode_headers(List.keydelete(headers, "content-type", 0)),
           to_charlist(elem(type, 1)), body || ""}
        else
          {to_charlist(url), encode_headers(headers)}
        end

      case :httpc.request(method, request, http_options(timeout), body_format: :binary) do
        {:ok, {{_, status, _}, response_headers, bytes}} when status in 200..299 ->
          {:ok, {Map.new(response_headers, fn {k, v} -> {to_string(k), to_string(v)} end), bytes}}

        {:ok, {{_, 404, _}, _, _}} ->
          {:error, :not_found}

        {:ok, {{_, 412, _}, _, _}} ->
          {:error, :upload_changed}

        _ ->
          {:error, :storage_unavailable}
      end
    end
  end

  defp sign(method, key, browser?, opts) do
    case config() do
      %{} = settings ->
        endpoint = if browser?, do: settings.browser_endpoint, else: settings.endpoint
        uri = URI.parse(endpoint)

        aws = %{
          scheme: uri.scheme <> "://",
          host: uri.host,
          port: uri.port,
          region: settings.region,
          access_key_id: settings.access_key_id,
          secret_access_key: settings.secret_access_key,
          security_token: settings.security_token
        }

        ExAws.S3.presigned_url(
          aws,
          method,
          settings.bucket,
          key,
          opts ++ [virtual_host: settings.virtual_host]
        )

      _ ->
        {:error, :storage_not_configured}
    end
  end

  defp config, do: Application.get_env(:ritmica, :media_s3)

  defp encode_headers(headers) do
    Enum.map(headers, fn {k, v} -> {to_charlist(k), to_charlist(v)} end)
  end

  defp http_options(timeout) do
    [
      autoredirect: false,
      autoretry: 0,
      connect_timeout: min(3_000, timeout),
      timeout: timeout,
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]
  end
end

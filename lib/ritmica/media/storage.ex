defmodule Ritmica.Media.Storage do
  @moduledoc false

  # Leave headroom for database work and the LiveView event itself. A deadline
  # must be created before entering a transaction and shared by every S3 request
  # made while database locks are held.
  @transaction_budget 8_000

  def deadline(milliseconds \\ @transaction_budget),
    do: System.monotonic_time(:millisecond) + milliseconds

  def backend, do: Application.get_env(:ritmica, :media_storage, Ritmica.Media.S3)

  def configured?, do: backend().configured?()
  def upload_url(key, mime_type, size), do: backend().upload_url(key, mime_type, size)
  def get_url(key), do: backend().get_url(key)
  # A bucket-level 404 must never confirm the absence of an individual object.
  def check_bucket(deadline), do: bounded(:check_bucket, [], deadline)

  def head(key), do: backend().head(key)
  def head(key, deadline), do: bounded(:head, [key], deadline)

  def copy(source, destination, etag, deadline),
    do: bounded(:copy, [source, destination, etag], deadline)

  def get(key), do: backend().get(key)
  def get(key, deadline), do: bounded(:get, [key], deadline)
  def put(key, bytes, mime_type), do: backend().put(key, bytes, mime_type)
  def put(key, bytes, mime_type, deadline), do: bounded(:put, [key, bytes, mime_type], deadline)
  def delete(key), do: backend().delete(key)
  def delete(key, deadline), do: bounded(:delete, [key], deadline)

  defp bounded(action, args, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining > 0 do
      result = apply(backend(), action, args ++ [remaining])

      if System.monotonic_time(:millisecond) < deadline,
        do: result,
        else: {:error, :storage_timeout}
    else
      {:error, :storage_timeout}
    end
  end
end

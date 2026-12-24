defmodule Ritmica.TestMediaStorage do
  @moduledoc false
  use Agent

  def start_link(_), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  def configured?, do: true

  def upload_url(key, mime_type, _size) do
    {:ok,
     %{url: "https://storage.example/upload/#{key}", headers: %{"content-type" => mime_type}}}
  end

  def put_uploaded("https://storage.example/upload/" <> key, bytes, mime_type),
    do: put(key, bytes, mime_type)

  def get_url(key), do: {:ok, "https://storage.example/read/#{key}"}

  # Observe or simulate a failed bounded request in the process running a test.
  def intercept_bounded_requests(interceptor),
    do: Process.put({__MODULE__, :bounded_request}, interceptor)

  def check_bucket(timeout), do: bounded(:check_bucket, timeout, fn -> :ok end)

  def head(key, timeout), do: bounded(:head, timeout, fn -> head(key) end)

  def head(key) do
    case Agent.get(__MODULE__, &Map.get(&1, key)) do
      nil -> {:error, :not_found}
      info -> {:ok, Map.delete(info, :bytes)}
    end
  end

  def copy(source, destination, etag, timeout),
    do: bounded(:copy, timeout, fn -> copy(source, destination, etag) end)

  def copy(source, destination, etag) do
    Agent.get_and_update(__MODULE__, fn state ->
      case Map.get(state, source) do
        %{etag: ^etag} = info -> {:ok, Map.put(state, destination, info)}
        _ -> {{:error, :upload_changed}, state}
      end
    end)
  end

  def get(key, timeout), do: bounded(:get, timeout, fn -> get(key) end)

  def get(key) do
    case Agent.get(__MODULE__, &Map.get(&1, key)) do
      nil -> {:error, :not_found}
      %{bytes: bytes} -> {:ok, bytes}
    end
  end

  def put(key, bytes, mime_type, timeout),
    do: bounded(:put, timeout, fn -> put(key, bytes, mime_type) end)

  def put(key, bytes, mime_type) do
    info = %{
      bytes: bytes,
      size: byte_size(bytes),
      mime_type: mime_type,
      etag: Base.encode16(:crypto.hash(:md5, bytes), case: :lower)
    }

    Agent.update(__MODULE__, &Map.put(&1, key, info))
  end

  def delete(key), do: Agent.update(__MODULE__, &Map.delete(&1, key))
  def delete(key, timeout), do: bounded(:delete, timeout, fn -> delete(key) end)

  defp bounded(action, timeout, perform) do
    case Process.get({__MODULE__, :bounded_request}) do
      nil -> perform.()
      interceptor -> interceptor.(action, timeout, perform)
    end
  end
end

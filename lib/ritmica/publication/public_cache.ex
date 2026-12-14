defmodule Ritmica.Publication.PublicCache do
  @moduledoc false
  use GenServer
  import Ecto.Query

  alias Ritmica.{Catalog, Repo}

  @ttl :timer.minutes(10)
  @budget 64 * 1024 * 1024

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  # Scope and publication are checked by the caller before consulting the cache.
  def catalog(org, slug) do
    revision = revision(org)
    key = {:catalog, org, Repo.organization_prefix(), revision}

    case get(key) do
      {:ok, _} = result ->
        result

      nil ->
        with {:ok, _} = result <- Catalog.public_catalog(slug) do
          if revision(org) == revision, do: remember(key, result)
          result
        end
    end
  end

  def configuration(version, branch_id, build) do
    key =
      {:configuration, version.organization_id, version.id, Ecto.get_meta(version, :prefix),
       branch_id}

    get(key) || remember(key, build.())
  end

  defp revision(org) do
    Repo.one(
      from(r in "public_catalog_revisions",
        where: r.organization_id == ^org,
        select: r.revision
      )
    )
  end

  defp get(key) do
    case :ets.lookup(__MODULE__, key) do
      [{^key, written, access, _, value}] ->
        now = now()

        if now - written <= @ttl do
          if now - access >= 30_000, do: GenServer.cast(__MODULE__, {:touch, key, now})
          hit(key, :hit)
          value
        else
          hit(key, :miss)
          nil
        end

      [] ->
        hit(key, :miss)
        nil
    end
  rescue
    ArgumentError ->
      hit(key, :unavailable)
      nil
  end

  defp hit(key, outcome) do
    :telemetry.execute([:ritmica, :publication, :cache], %{count: 1}, %{
      cache: elem(key, 0),
      outcome: outcome
    })
  end

  defp remember(key, value) do
    GenServer.cast(__MODULE__, {:remember, key, value})
    value
  end

  @impl true
  def init(nil) do
    :ets.new(__MODULE__, [:named_table, :protected, read_concurrency: true])
    Process.send_after(self(), :expire, @ttl)
    {:ok, 0}
  end

  @impl true
  def handle_cast({:touch, key, now}, bytes) do
    :ets.update_element(__MODULE__, key, {3, now})
    {:noreply, bytes}
  end

  def handle_cast({:remember, key, value}, bytes) do
    size = :erlang.external_size({key, value})
    now = now()

    bytes =
      case :ets.lookup(__MODULE__, key) do
        [{^key, written, _, _, _}] when now - written <= @ttl ->
          bytes

        _ when size <= @budget ->
          bytes = evict(remove(key, bytes), size)
          :ets.insert(__MODULE__, {key, now, now, size, value})
          bytes + size

        _ ->
          bytes
      end

    {:noreply, bytes}
  end

  @impl true
  def handle_info(:expire, bytes) do
    cutoff = now() - @ttl

    expired =
      :ets.select(__MODULE__, [{{:"$1", :"$2", :_, :_, :_}, [{:<, :"$2", cutoff}], [:"$1"]}])

    bytes = Enum.reduce(expired, bytes, &remove/2)
    Process.send_after(self(), :expire, @ttl)
    {:noreply, bytes}
  end

  defp evict(bytes, size) when bytes + size <= @budget, do: bytes

  defp evict(bytes, size) do
    __MODULE__
    |> :ets.select([{{:"$1", :_, :"$2", :_, :_}, [], [{{:"$2", :"$1"}}]}])
    |> Enum.sort()
    |> Enum.reduce_while(bytes, fn {_, key}, total ->
      remaining = remove(key, total)
      if remaining + size <= @budget, do: {:halt, remaining}, else: {:cont, remaining}
    end)
  end

  defp remove(key, bytes) do
    case :ets.take(__MODULE__, key) do
      [{^key, _, _, size, _}] -> bytes - size
      [] -> bytes
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end

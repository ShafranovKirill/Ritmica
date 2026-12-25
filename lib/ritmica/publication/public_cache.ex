defmodule Ritmica.Publication.PublicCache do
  @moduledoc false
  use GenServer

  alias Ritmica.{Catalog, Repo}

  @ttl :timer.minutes(10)
  @budget 64 * 1024 * 1024

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  # Scope and publication are checked by the caller before consulting the cache.
  def catalog(org, slug) do
    revision = Catalog.public_revision(org)
    key = {:catalog, org, Repo.organization_prefix(), revision}

    get(key) || miss(key, org, slug, revision)
  end

  def preview_catalog(org) do
    key = {:preview_catalog, org, Repo.organization_prefix(), Catalog.public_revision(org)}

    get(key) ||
      case Catalog.preview_catalog(org) do
        {:ok, _} = result -> remember(key, result)
        error -> error
      end
  end

  def gallery_photo(key), do: lookup(key)

  def gallery_photo(key, build) do
    lookup(key) ||
      :global.trans(
        {key, self()},
        fn ->
          lookup(key) ||
            case build.() do
              {:ok, _} = result ->
                GenServer.call(__MODULE__, {:remember_photo, key, result})
                result

              error ->
                error
            end
        end,
        [node()]
      )
  end

  # Only an explicitly replayable read may unwind the transaction. Never
  # wait inside a command, a nested scope or the retry itself.
  def read(fun) do
    if Repo.in_transaction?() do
      fun.()
    else
      case attempt(fun) do
        {:pending, key} ->
          {us, _} = :timer.tc(fn -> await_build(key) end)
          :telemetry.execute([:ritmica, :publication, :catalog_wait], %{microseconds: us}, %{})
          fun.()

        {:done, result} ->
          result
      end
    end
  end

  defp attempt(fun) do
    token = make_ref()
    Process.put({__MODULE__, :read}, token)

    try do
      {:done, fun.()}
    catch
      {^token, key} -> {:pending, key}
    after
      Process.delete({__MODULE__, :read})
    end
  end

  defp await_build(key) do
    GenServer.call(__MODULE__, {:await, key}, 50)
  catch
    :exit, _ -> :unavailable
  end

  defp miss(key, org, slug, version) do
    case claim(key) do
      :leader ->
        try do
          lookup(key) || build(key, org, slug, version)
        after
          GenServer.cast(__MODULE__, {:release, key, self()})
        end

      :busy ->
        case Process.get({__MODULE__, :read}) do
          nil -> Catalog.public_catalog(slug)
          token -> throw({token, key})
        end

      :unavailable ->
        Catalog.public_catalog(slug)
    end
  end

  defp build(key, org, slug, version) do
    with {:ok, _} = result <- Catalog.public_catalog(slug) do
      if Catalog.public_revision(org) == version,
        do: remember(key, result),
        else: Catalog.public_catalog(slug)
    end
  end

  defp claim(key) do
    GenServer.call(__MODULE__, {:claim, key}, 50)
  catch
    :exit, _ ->
      GenServer.cast(__MODULE__, {:release, key, self()})
      :unavailable
  end

  def configuration(version, branch_id, build) do
    key =
      {:configuration, version.organization_id, version.id, Ecto.get_meta(version, :prefix),
       branch_id}

    get(key) || remember(key, build.())
  end

  defp get(key) do
    lookup(key, true)
  end

  defp lookup(key, report? \\ false) do
    result =
      case :ets.lookup(__MODULE__, key) do
        [{^key, written, access, _, value}] ->
          now = now()

          if now - written <= @ttl do
            if now - access >= 30_000, do: GenServer.cast(__MODULE__, {:touch, key, now})
            value
          else
            nil
          end

        [] ->
          nil
      end

    if report?, do: hit(key, if(result, do: :hit, else: :miss))
    result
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

  # Separate three-element rows are ignored by expiry and size eviction.
  @impl true
  def handle_call({:claim, key}, {pid, _}, bytes) do
    case :ets.lookup(__MODULE__, {:pending, key}) do
      [] ->
        ref = Process.monitor(pid)
        Process.send_after(self(), {:expire_claim, ref, pid}, 50)
        :ets.insert(__MODULE__, [{{:pending, key}, {pid, ref}, []}, {ref, key}])
        {:reply, :leader, bytes}

      [_] ->
        {:reply, :busy, bytes}
    end
  end

  def handle_call({:await, key}, from, bytes) do
    case :ets.lookup(__MODULE__, {:pending, key}) do
      [] ->
        {:reply, :retry, bytes}

      [{id, leader, waiting}] ->
        :ets.insert(__MODULE__, {id, leader, [from | waiting]})
        {:noreply, bytes}
    end
  end

  def handle_call({:remember_photo, key, value}, _from, bytes),
    do: {:reply, :ok, store(key, value, bytes)}

  defp release(key, pid) do
    case :ets.lookup(__MODULE__, {:pending, key}) do
      [{id, {^pid, ref}, waiting}] ->
        Process.demonitor(ref, [:flush])
        :ets.delete(__MODULE__, id)
        :ets.delete(__MODULE__, ref)
        Enum.each(waiting, &GenServer.reply(&1, :retry))

      _ ->
        :ok
    end
  end

  @impl true
  def handle_cast({:release, key, pid}, bytes) do
    release(key, pid)
    {:noreply, bytes}
  end

  def handle_cast({:touch, key, now}, bytes) do
    :ets.update_element(__MODULE__, key, {3, now})
    {:noreply, bytes}
  end

  def handle_cast({:remember, key, value}, bytes), do: {:noreply, store(key, value, bytes)}

  defp store(key, value, bytes) do
    size = :erlang.external_size({key, value})
    now = now()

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
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _}, bytes) do
    for {_, key} <- :ets.lookup(__MODULE__, ref), do: release(key, pid)
    {:noreply, bytes}
  end

  def handle_info({:expire_claim, ref, pid}, bytes) do
    for {_, key} <- :ets.lookup(__MODULE__, ref), do: release(key, pid)
    {:noreply, bytes}
  end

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

defmodule Ritmica.Publication.EditorPreview do
  @moduledoc false
  use GenServer

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  def put(scope, content) do
    token = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
    GenServer.call(__MODULE__, {:put, token, scope, content})
  end

  def fetch(token, scope) do
    case :ets.lookup(__MODULE__, token) do
      [{^token, ^scope, content}] -> {:ok, content}
      _ -> {:error, :not_found}
    end
  end

  def clear, do: GenServer.cast(__MODULE__, {:clear, self()})

  @impl true
  def init(editors) do
    :ets.new(__MODULE__, [:named_table, :protected, read_concurrency: true])
    {:ok, editors}
  end

  @impl true
  def handle_call({:put, token, scope, content}, {pid, _}, editors) do
    monitor =
      case editors do
        %{^pid => {monitor, previous}} ->
          :ets.delete(__MODULE__, previous)
          monitor

        _ ->
          Process.monitor(pid)
      end

    :ets.insert(__MODULE__, {token, scope, content})
    {:reply, token, Map.put(editors, pid, {monitor, token})}
  end

  @impl true
  def handle_cast({:clear, pid}, editors) do
    case Map.pop(editors, pid) do
      {nil, editors} ->
        {:noreply, editors}

      {{monitor, token}, editors} ->
        Process.demonitor(monitor, [:flush])
        :ets.delete(__MODULE__, token)
        {:noreply, editors}
    end
  end

  @impl true
  def handle_info({:DOWN, _, :process, pid, _}, editors) do
    {{_, token}, editors} = Map.pop!(editors, pid)
    :ets.delete(__MODULE__, token)
    {:noreply, editors}
  end
end

defmodule Ritmica.ActionProbe do
  @moduledoc """
  Optional process-local accounting. Durations use native units. Only trace events
  carry ephemeral correlation data, never metric dimensions or business inputs.
  """

  def span(kind, fun) when kind in [:notification, :timer, :command] do
    :telemetry.span([:ritmica, kind], %{}, fn -> {fun.(), %{}} end)
  end

  def job_meta do
    case Process.get(__MODULE__) do
      %{trace: id} -> %{"action_trace" => id}
      _ -> %{}
    end
  end

  def attach do
    spans = [
      [:phoenix, :router_dispatch],
      [:oban, :job],
      [:phoenix, :live_view, :mount],
      [:phoenix, :live_view, :handle_params],
      [:phoenix, :live_view, :handle_event],
      [:ritmica, :notification],
      [:ritmica, :timer],
      [:ritmica, :command]
    ]

    events = for prefix <- spans, phase <- [:start, :stop, :exception], do: prefix ++ [phase]

    :telemetry.attach_many(
      __MODULE__,
      [[:ritmica, :repo, :query] | events],
      &__MODULE__.handle/4,
      nil
    )
  end

  def handle([:ritmica, :repo, :query], times, meta, _) do
    if state = Process.get(__MODULE__) do
      rows =
        case meta.result do
          {:ok, %{rows: list}} when is_list(list) -> length(list)
          _ -> 0
        end

      Process.put(__MODULE__, %{
        state
        | sql: state.sql + 1,
          rows: state.rows + rows,
          db: state.db + Map.get(times, :query_time, 0),
          pool: state.pool + Map.get(times, :queue_time, 0)
      })
    end
  end

  def handle(event, times, meta, _) do
    {phase, prefix} = List.pop_at(event, -1)

    case phase do
      :start -> start(prefix, meta)
      _ -> finish(prefix, phase, times, meta)
    end
  end

  # The disconnected render is already included in HTTP. Nested callbacks
  # contribute to the outer action, including all their Repo events.
  defp start(prefix, meta) do
    if parent = Process.get(__MODULE__) do
      Process.put(__MODULE__, %{parent | depth: parent.depth + 1})
    else
      trace = Base.url_encode64(:crypto.strong_rand_bytes(12))

      cause =
        case meta do
          %{job: %{meta: %{"action_trace" => id}}} when is_binary(id) and byte_size(id) == 16 ->
            id

          _ ->
            nil
        end

      Process.put(__MODULE__, %{
        prefix: prefix,
        depth: 0,
        trace: trace,
        cause: cause,
        sql: 0,
        db: 0,
        pool: 0,
        rows: 0
      })
    end
  end

  defp finish(prefix, phase, times, meta) do
    case Process.get(__MODULE__) do
      %{depth: n} = state when n > 0 ->
        Process.put(__MODULE__, %{state | depth: n - 1})

      %{prefix: ^prefix} = state ->
        Process.delete(__MODULE__)

        kind =
          case prefix do
            [:phoenix, :router_dispatch] ->
              :http

            [:phoenix, :live_view, :mount] ->
              :mount

            [:phoenix, :live_view, :handle_params] ->
              if Process.put({__MODULE__, :connected}, true), do: :navigation, else: :connect

            [:phoenix, :live_view, :handle_event] ->
              :event

            [_, kind] ->
              kind
          end

        values =
          state |> Map.take([:sql, :rows, :db, :pool]) |> Map.put(:duration, times.duration)

        values =
          case meta do
            %{conn: %{resp_body: body}} when is_binary(body) ->
              Map.put(values, :bytes, byte_size(body))

            _ ->
              values
          end

        labels = %{kind: kind, outcome: phase}
        :telemetry.execute([:ritmica, :action], values, labels)

        :telemetry.execute(
          [:ritmica, :action_trace],
          values,
          Map.merge(labels, Map.take(state, [:trace, :cause]))
        )

      _ ->
        :ok
    end
  end
end

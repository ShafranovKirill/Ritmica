defmodule Ritmica.Measurements do
  @moduledoc "Low-cardinality native durations without connection, job or error data."

  def attach do
    if Application.get_env(:ritmica, :action_probe, false), do: Ritmica.ActionProbe.attach()

    events =
      for prefix <- [[:phoenix, :router_dispatch], [:oban, :job]],
          outcome <- [:stop, :exception],
          do: prefix ++ [outcome]

    case :telemetry.attach_many(__MODULE__, events, &__MODULE__.handle/4, nil) do
      :ok -> :ok
      {:error, :already_exists} -> :ok
    end
  end

  def handle([source, _, outcome], %{duration: duration}, _, _) do
    kind = if source == :oban, do: :job, else: :request

    :telemetry.execute([:ritmica, :duration], %{duration: duration}, %{
      kind: kind,
      outcome: outcome
    })
  end
end

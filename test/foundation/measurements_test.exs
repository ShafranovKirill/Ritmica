defmodule Ritmica.MeasurementsTest do
  use ExUnit.Case, async: false

  test "request and job timings discard sensitive metadata" do
    id = make_ref()
    :ok = :telemetry.attach(id, [:ritmica, :duration], &__MODULE__.receive_metric/4, self())
    on_exit(fn -> :telemetry.detach(id) end)

    for {event, kind} <- [
          {[:phoenix, :router_dispatch, :stop], :request},
          {[:oban, :job, :exception], :job}
        ] do
      Ritmica.Measurements.handle(
        event,
        %{duration: 123},
        %{args: "secret", params: "secret", reason: "secret"},
        nil
      )

      outcome = List.last(event)
      assert_received {%{duration: 123}, %{kind: ^kind, outcome: ^outcome} = metadata}
      assert map_size(metadata) == 2
    end
  end

  def receive_metric(_, measurements, metadata, pid), do: send(pid, {measurements, metadata})
end

defmodule Ritmica.IndependentConnections do
  @moduledoc false
  import ExUnit.Assertions
  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.Repo

  def unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  def race(inputs, operation) do
    caller = self()

    tasks =
      for input <- inputs do
        Task.async(fn ->
          unboxed(fn ->
            %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
            send(caller, {:ready, self(), backend})
            assert_receive :go, 5_000

            operation.(input)
          end)
        end)
      end

    backends =
      for %{pid: pid} <- tasks do
        assert_receive {:ready, ^pid, backend}, 5_000
        backend
      end

    assert length(Enum.uniq(backends)) == length(inputs)
    Enum.each(tasks, &send(&1.pid, :go))
    Task.await_many(tasks)
  end
end

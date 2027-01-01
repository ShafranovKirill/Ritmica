unless Mix.env() == :test and Ritmica.Repo.config()[:database] == "ritmica_test",
  do: raise("Use ritmica_test")

defmodule Relix020Profile do
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Access, QueryProbe, Repo, Spaces, TestFixtures}
  alias Ritmica.Scheduling.Windows
  alias Ritmica.ShiftCancellations.Preview

  def run do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, ownership_timeout: 300_000)
    Repo.query!("SET LOCAL jit = off")
    IO.puts("Relix #{Application.spec(:relix_relations, :vsn)}")
    s = studio("relix-020")
    a = s.owner.id
    o = s.org.id
    start = moment(s, ~T[10:00:00])

    rows =
      for i <- 1..100 do
        %{
          performer_id: performer(s, "Trainer #{i}").id,
          starts_at: start,
          ends_at: DateTime.add(start, 60, :minute),
          service_ids: nil,
          kind: :closed
        }
      end

    locations = [s.branch.id | for(i <- 2..100, do: TestFixtures.add_branch(s, "Office #{i}").id)]

    for n <- [1, 10, 100] do
      items = Enum.take(rows, n)
      plan = %{linked: for(id <- Enum.take(locations, n), do: {1, id})}

      measure("windows#{n}", fn ->
        {:ok, result} = Windows.preview(a, o, s.branch.id, items)
        ^n = length(result)
      end)

      measure("branches#{n}", fn ->
        {:ok, :ok} =
          Access.run(a, o, :member, fn member -> {:ok, Preview.allowed(member, plan)} end)
      end)

      ids = Enum.take(locations, n)
      measure("spaces#{n}", fn -> ^n = map_size(Spaces.service_options(o, ids)) end)
    end

    for n <- [100, 10000] do
      rows = for i <- 1..n, do: %{id: i}

      measure("reports#{n}", fn ->
        ^rows = Ritmica.Reports.Relations.rows(rows, :import_files, {:account, a}, :exchange_file)
      end)
    end
  after
    Ecto.Adapters.SQL.Sandbox.checkin(Repo)
  end

  defp measure(name, run) do
    for _ <- 1..3, do: run.()
    {_, _, qs} = QueryProbe.capture(run, self())

    QueryProbe.plans(
      name,
      Enum.filter(
        qs,
        &(QueryProbe.source(&1) in ~w(performer_branches branches branch_spaces branch_space_services service_branches offerings))
      )
    )

    samples =
      for _ <- 1..15 do
        :erlang.garbage_collect()
        {us, _} = :timer.tc(run)
        {:memory, bytes} = Process.info(self(), :memory)
        {us, bytes}
      end

    IO.inspect(
      {name, length(qs), Enum.sum_by(qs, & &1.rows), Enum.at(Enum.sort(samples), 7) |> elem(0),
       Enum.at(Enum.sort(Enum.map(samples, &elem(&1, 1))), 7)},
      label: "PROFILE"
    )
  end
end

Relix020Profile.run()

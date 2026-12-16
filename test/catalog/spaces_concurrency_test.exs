defmodule Ritmica.Catalog.SpacesConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Ritmica.TestFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.{Organizations, Repo, Spaces}

  test "two actors cannot archive the last two spaces on independent connections" do
    {operator, studio, actor, rooms} =
      unboxed(fn ->
        operator = operator()
        studio = business(operator, "spaces-concurrency-#{operator.id}")
        actor = account("Other owner")
        grant(operator, studio.org, actor, :owner)

        assert {:ok, _} =
                 Organizations.update_branch(studio.owner.id, studio.org.id, studio.branch.id, %{
                   "spaces" => [%{"name" => "Second"}]
                 })

        assert {:ok, [_, _] = rows} =
                 Spaces.list_spaces(studio.owner.id, studio.org.id, studio.branch.id)

        {operator, studio, actor, rows}
      end)

    on_exit(fn -> unboxed(fn -> clean_up(operator, studio, actor) end) end)
    caller = self()
    org = studio.org.id
    branch = studio.branch.id

    tasks =
      for {room, account} <- Enum.zip(rooms, [studio.owner, actor]) do
        Task.async(fn ->
          unboxed(fn ->
            %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
            send(caller, {:ready, self(), backend})
            assert_receive :go, 5_000

            Organizations.update_branch(account.id, org, branch, %{
              "spaces" => [%{"id" => room.id, "archived" => true}]
            })
          end)
        end)
      end

    backends =
      for %{pid: pid} <- tasks do
        assert_receive {:ready, ^pid, backend}, 5_000
        backend
      end

    assert length(Enum.uniq(backends)) == 2
    Enum.each(tasks, &send(&1.pid, :go))
    results = Task.await_many(tasks)

    assert [{:ok, _}] = Enum.filter(results, &match?({:ok, _}, &1))
    assert [{:error, {:space, 0, changeset}}] = Enum.filter(results, &match?({:error, _}, &1))
    assert changeset.errors[:archived]
    assert {:ok, [_]} = unboxed(fn -> Spaces.list_spaces(studio.owner.id, org, branch) end)
  end

  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp clean_up(operator, studio, actor) do
    org = studio.org.id

    for table <-
          ~w(audit_events invitation_branches membership_branches invitations memberships branches) do
      Repo.delete_all(from(row in table, where: row.organization_id == ^org))
    end

    Repo.delete_all(
      from(r in "organization_routes", prefix: "platform", where: r.organization_id == ^org)
    )

    Repo.delete!(studio.org)
    Enum.each([actor, studio.owner, operator], &Repo.delete!/1)
  end
end

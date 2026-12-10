defmodule Ritmica.OrganizationMigratorTest do
  use ExUnit.Case, async: false

  import Ritmica.TestFixtures, only: [provisioned_business: 1]

  alias Ritmica.{OrganizationMigrator, Organizations, Repo}

  test "repeated runs reconcile a stale route from its schema history and leave the other studio accessible" do
    adapter = Repo.__adapter__()
    suffix = :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)

    opts =
      Keyword.merge(Repo.config(),
        database: "ritmica_migrator_test_#{suffix}",
        pool: DBConnection.ConnectionPool,
        pool_size: 4
      )

    assert :ok = adapter.storage_up(opts)
    on_exit(fn -> assert :ok = adapter.storage_down(opts) end)

    repo = start_supervised!({Repo, Keyword.put(opts, :name, nil)})
    previous = Repo.put_dynamic_repo(repo)

    try do
      Ecto.Migrator.run(Repo, :up, to: 20_261_210_000_099, log: false, log_migrations_sql: false)
      first = provisioned_business("stale-summary")
      assert [1, 2] = OrganizationMigrator.history(first.org.id)
      Ecto.Migrator.run(Repo, :up, all: true, log: false, log_migrations_sql: false)
      assert {:ok, %{errors: errors}} = OrganizationMigrator.run()
      assert errors == %{}
      assert {:ok, [branch]} = Organizations.list_branches(first.owner.id, first.org.id)
      assert branch.id == first.branch.id
      second = provisioned_business("other-cabinet")
      target = OrganizationMigrator.target()

      assert [1, 2, 3, ^target] = OrganizationMigrator.history(first.org.id)

      Repo.query!(
        "UPDATE platform.organization_routes SET schema_version = 1 WHERE organization_id = $1",
        [first.org.id]
      )

      for _ <- 1..2 do
        Repo.checkout(fn ->
          [[reader_backend]] = Repo.query!("SELECT pg_backend_pid()").rows

          migrator =
            Task.async(fn ->
              Repo.put_dynamic_repo(repo)

              Repo.checkout(fn ->
                [[worker_backend]] = Repo.query!("SELECT pg_backend_pid()").rows
                {worker_backend, OrganizationMigrator.run(batch_size: 1)}
              end)
            end)

          assert {worker_backend, {:ok, %{updated: 2, errors: %{}}}} =
                   Task.await(migrator, 15_000)

          refute worker_backend == reader_backend
        end)

        assert [1, 2, 3, ^target] = OrganizationMigrator.history(first.org.id)

        first_id = first.org.id

        assert [[^first_id, "studio", ^target, %DateTime{}, nil]] =
                 Enum.filter(OrganizationMigrator.status(), &(hd(&1) == first_id))

        assert {:ok, [%{id: branch_id}]} =
                 Organizations.list_branches(second.owner.id, second.org.id)

        assert branch_id == second.branch.id
      end
    after
      Repo.put_dynamic_repo(previous)
    end
  end
end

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
      # Current commands require the expanded shared registry. The studio still
      # starts on v2, as it would during a rolling migration.
      [registry] = Path.wildcard("priv/repo/migrations/20261211000100_*.exs")
      [{module, _}] = Code.compile_file(registry)
      Ecto.Migrator.up(Repo, 20_261_211_000_100, module, log: false)
      # Reproduce the old writer. Current branch commands require v13 tables.
      operator = Ritmica.TestFixtures.operator()
      owner = Ritmica.TestFixtures.account("Owner")
      slug = "stale-summary"

      {:ok, org} =
        Organizations.provision_empty(
          operator.id,
          slug,
          %{name: slug, slug: slug, mode: :pro},
          %{}
        )

      {:ok, old_branch} =
        Ritmica.OrganizationStorage.run(org.id, fn ->
          Repo.insert(%Ritmica.Organizations.Branch{
            organization_id: org.id,
            name: "Main",
            time_zone: "Europe/Moscow",
            default: true
          })
        end)

      Ritmica.TestFixtures.grant(operator, org, owner, :owner)
      first = %{org: org, owner: owner, branch: old_branch}
      assert [1, 2] = OrganizationMigrator.history(first.org.id)
      Ecto.Migrator.run(Repo, :up, all: true, log: false, log_migrations_sql: false)
      # A pre-existing column makes v5 fail after v3 and v4 committed.
      prefix = Ritmica.OrganizationStorage.studio_prefix(first.org.id)
      Repo.query!("ALTER TABLE #{prefix}.branches ADD COLUMN landmarks text")
      assert {:error, {:studio_migrations_failed, failed}} = OrganizationMigrator.run()
      assert failed.errors[first.org.id] == "duplicate_column"
      assert OrganizationMigrator.history(first.org.id) == [1, 2, 3, 4]
      Repo.query!("ALTER TABLE #{prefix}.branches DROP COLUMN landmarks")
      # Pause immediately after the first batch has been selected. Provision
      # another studio on an independent connection while the release lock is held.
      parent = self()
      event = [:ritmica, :repo, :query]
      handler = {__MODULE__, make_ref()}

      :telemetry.attach(
        handler,
        event,
        fn _, _, metadata, _ ->
          if Process.delete(:pause_after_batch) do
            if String.contains?(metadata.query, "ORDER BY organization_id LIMIT") do
              send(parent, {:batch_selected, self()})

              receive do
                :resume_migration -> :ok
              after
                15_000 -> raise "concurrent provisioning timed out"
              end
            else
              Process.put(:pause_after_batch, true)
            end
          end
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      release =
        Task.async(fn ->
          Repo.put_dynamic_repo(repo)
          Process.put(:pause_after_batch, true)
          OrganizationMigrator.run(batch_size: 1)
        end)

      assert_receive {:batch_selected, worker}, 5_000
      second = provisioned_business("other-cabinet")
      send(worker, :resume_migration)
      assert {:ok, %{errors: errors}} = Task.await(release, 15_000)
      assert errors == %{}
      assert {:ok, [branch]} = Organizations.list_branches(first.owner.id, first.org.id)
      assert branch.id == first.branch.id
      assert branch.active_space_count == 1
      target = OrganizationMigrator.target()

      assert OrganizationMigrator.history(first.org.id) == Enum.to_list(1..target)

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

        assert OrganizationMigrator.history(first.org.id) == Enum.to_list(1..target)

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

Code.require_file("../support/migration_case.exs", __DIR__)

defmodule Ritmica.OrganizationMigratorTest do
  use Ritmica.MigrationCase, async: false

  import Ritmica.TestFixtures, only: [provisioned_business: 1]

  alias Ritmica.{OrganizationMigrator, Organizations, Repo}

  @tag :database
  test "v25 refuses existing phone collisions without losing either customer and can retry",
       %{migrations: migrations} do
    Ecto.Migrator.run(Repo, migrations, :up,
      to: 20_261_218_120_000,
      log: false,
      log_migrations_sql: false
    )

    %{org: org, branch: branch} = provisioned_business("phone-upgrade")
    assert List.last(OrganizationMigrator.history(org.id)) == 24
    table = Ritmica.OrganizationStorage.studio_prefix(org.id) <> ".customers"

    %{rows: [[first], [second]]} =
      Repo.query!(
        """
        INSERT INTO #{table} (organization_id, branch_id, name, phone, inserted_at, updated_at)
        SELECT $1, $2, 'Client ' || n, '+79990001122', now(), now()
        FROM generate_series(1,2) n RETURNING id
        """,
        [org.id, branch.id]
      )

    Ecto.Migrator.run(Repo, migrations, :up, all: true, log: false, log_migrations_sql: false)
    assert {:error, {:studio_migrations_failed, failed}} = OrganizationMigrator.run()
    assert failed.errors[org.id] == "exclusion_violation"
    assert List.last(OrganizationMigrator.history(org.id)) == 24

    assert [[^first], [^second]] =
             Repo.query!("SELECT id FROM #{table} WHERE phone IS NOT NULL ORDER BY id").rows

    Repo.query!("UPDATE #{table} SET phone = NULL WHERE id = $1", [second])
    assert {:ok, _} = OrganizationMigrator.run()
    assert {:ok, %{errors: errors}} = OrganizationMigrator.run()
    assert errors == %{}
    assert List.last(OrganizationMigrator.history(org.id)) == OrganizationMigrator.target()

    assert {:error, %Postgrex.Error{postgres: %{code: :exclusion_violation}}} =
             Repo.query("UPDATE #{table} SET phone = '+79990001122' WHERE id = $1", [second])
  end

  @tag :database
  test "repeated runs reconcile a stale route from its schema history and leave the other studio accessible",
       %{repo: repo, migrations: migrations} do
    Ecto.Migrator.run(Repo, migrations, :up,
      to: 20_261_210_000_099,
      log: false,
      log_migrations_sql: false
    )

    # Current commands require the expanded shared registry. The studio still
    # starts on v2, as it would during a rolling migration.
    module = Map.fetch!(Map.new(migrations), 20_261_211_000_100)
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
    Ecto.Migrator.run(Repo, migrations, :up, all: true, log: false, log_migrations_sql: false)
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
  end
end

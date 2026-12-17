defmodule Ritmica.OrganizationGeneratorTest do
  use ExUnit.Case, async: false
  alias Mix.Tasks.Ritmica.Gen.Studio
  alias Ritmica.{OrganizationMigrator, OrganizationVersions, Repo}

  setup %{tmp_dir: tmp} do
    dir = Path.join(tmp, "migrations")
    File.cp_r!("priv/repo/migrations", dir)
    %{dir: dir, next: OrganizationMigrator.target() + 1}
  end

  @moduletag :tmp_dir
  test "rejects gaps, reused numbers and duplicate history without rewriting files", %{
    dir: dir,
    next: n
  } do
    files = OrganizationVersions.files(dir)
    before = Enum.map(files, &File.read!/1)
    assert_raise Mix.Error, fn -> Studio.generate!(dir, n + 1, "gap") end
    file = Studio.generate!(dir, n, "private", studio_only: true)
    refute File.read!(file) =~ "'public'"
    assert_raise Mix.Error, fn -> Studio.generate!(dir, n, "again") end
    assert before == Enum.map(files, &File.read!/1)
    assert_raise ArgumentError, fn -> OrganizationVersions.history!(files ++ [file, file]) end

    assert_raise ArgumentError, fn ->
      OrganizationVersions.history!(Enum.drop(files, -1) ++ [file])
    end
  end

  test "fresh database, older studios, isolated failure and retry", %{dir: dir, next: n} do
    path = Studio.generate!(dir, n, "probe")
    patch = "EXECUTE format('ALTER TABLE %I.notes ADD COLUMN generator_probe integer', studio);"
    File.write!(path, String.replace(File.read!(path), "NULL;", patch))
    assert List.last(OrganizationVersions.history!(OrganizationVersions.files(dir))) == n

    opts =
      Keyword.merge(Repo.config(),
        database: "ritmica_generator_test_#{System.unique_integer([:positive])}",
        pool: DBConnection.ConnectionPool,
        pool_size: 4
      )

    adapter = Repo.__adapter__()
    assert :ok = adapter.storage_up(opts)
    on_exit(fn -> assert :ok = adapter.storage_down(opts) end)
    repo = start_supervised!({Repo, Keyword.put(opts, :name, nil)})
    previous = Repo.put_dynamic_repo(repo)

    try do
      Ecto.Migrator.run(Repo, :up, all: true, log: false)
      first = Ritmica.TestFixtures.provisioned_business("generator-first")
      second = Ritmica.TestFixtures.provisioned_business("generator-second")
      assert [_] = Ecto.Migrator.run(Repo, dir, :up, all: true, log: false)
      assert [] = Ecto.Migrator.run(Repo, dir, :up, all: true, log: false)
      Repo.query!("SELECT generator_probe FROM public.notes LIMIT 0")
      prefix = Ritmica.OrganizationStorage.studio_prefix(first.org.id)
      Repo.query!("ALTER TABLE #{prefix}.notes ADD COLUMN generator_probe integer")
      apply_patch = fn id -> Repo.query!("SELECT platform.apply_studio_v#{n}($1)", [id]) end
      assert_raise Postgrex.Error, fn -> apply_patch.(first.org.id) end
      assert List.last(OrganizationMigrator.history(first.org.id)) == n - 1
      apply_patch.(second.org.id)
      assert {:ok, [_]} = Ritmica.Organizations.list_branches(second.owner.id, second.org.id)
      Repo.query!("ALTER TABLE #{prefix}.notes DROP COLUMN generator_probe")
      parent = self()

      worker =
        Task.async(fn ->
          Repo.put_dynamic_repo(repo)

          Repo.transaction(fn ->
            apply_patch.(first.org.id)
            send(parent, :patch_uncommitted)

            receive do
              :finish -> :ok
            after
              15_000 -> raise "provisioning timeout"
            end
          end)
        end)

      assert_receive :patch_uncommitted, 5000
      # Run the database provisioning path before the release knows the new version.
      {:ok, fresh} =
        Repo.transaction(fn ->
          fresh =
            Repo.insert!(%Ritmica.Organizations.Organization{
              created_by_id: first.org.created_by_id,
              name: "Fresh",
              slug: "generator-fresh",
              creation_key: "generator-fresh",
              creation_fingerprint: :crypto.strong_rand_bytes(32)
            })

          {:ok, host} = Ritmica.SiteAddresses.subdomain_host(fresh.slug)
          {:ok, _} = Ritmica.SiteAddresses.reserve_permanent(fresh.created_by_id, fresh.id, host)
          Repo.query!("SELECT platform.provision_studio($1)", [fresh.id])
          fresh
        end)

      assert [[^n]] =
               Repo.query!(
                 "SELECT schema_version FROM platform.organization_routes WHERE organization_id=$1",
                 [fresh.id]
               ).rows

      assert OrganizationMigrator.history(fresh.id) == Enum.to_list(1..n)
      send(worker.pid, :finish)
      assert {:ok, :ok} = Task.await(worker, 15000)

      for id <- [first.org.id, second.org.id],
          do: assert(OrganizationMigrator.history(id) == Enum.to_list(1..n))
    after
      Repo.put_dynamic_repo(previous)
    end
  end
end

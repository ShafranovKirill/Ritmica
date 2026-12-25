Code.require_file("../support/migration_case.exs", __DIR__)

defmodule Ritmica.OrganizationMigratorTest do
  use Ritmica.MigrationCase, async: false

  import Ritmica.TestFixtures, only: [provisioned_business: 1]

  alias Ritmica.{OrganizationMigrator, Organizations, Repo}

  alias Ritmica.Scheduling.Projection
  alias Ritmica.SchedulingFixtures, as: Fixtures

  @tag :database
  test "the active cover is copied into its location gallery with the original kept private",
       %{migrations: migrations} do
    before = 20_261_224_000_400
    target = 20_261_225_000_100
    migration = Map.fetch!(Map.new(migrations), target)
    Ecto.Migrator.run(Repo, migrations, :up, to: before, log: false)
    studio = provisioned_business("cover-migration")
    ambiguous = provisioned_business("undecided-cover")
    color = provisioned_business("background-is-disabled")
    unpublished_company = provisioned_business("unpublished-company")
    for business <- [studio, ambiguous, color], do: Fixtures.public!(business)

    image = File.read!("priv/static/brand/exports/png/ritmica-symbol-burgundy-512.png")
    {:ok, variants, _} = Ritmica.Media.ImageVariants.framed(:cover, image, nil)

    {prefix, id} = published_cover(studio, image, variants, "published-cover")
    published_cover(ambiguous, image, variants, "first")
    published_cover(ambiguous, image, variants, "other")
    published_cover(color, image, variants, "hidden-background", "background")
    published_cover(unpublished_company, image, variants, "private-cover")
    {:ok, public} = Ritmica.Media.ImageVariants.catalog_photo(image)
    previous_photo = %{"id" => Ecto.UUID.generate(), "data" => public, "purpose" => "directions"}

    Repo.query!("UPDATE #{prefix}.branches SET media=$1 WHERE id=$2", [
      [previous_photo],
      studio.branch.id
    ])

    assert :ok = Ecto.Migrator.up(Repo, target, migration, log: false)

    assert {:ok, %{media: [^previous_photo, copy]}} =
             Organizations.get_branch(studio.owner.id, studio.org.id, studio.branch.id)

    assert %{
             "purpose" => "gallery",
             "id" => copied_id,
             "original" => source,
             "data" => derivative
           } = copy

    refute id == copied_id
    assert source == "data:image/png;base64," <> Base.encode64(image)
    assert derivative == "data:image/webp;base64," <> Base.encode64(variants.large)

    assert %{media: [^previous_photo, public_copy]} =
             prefix |> Ritmica.Organizations.Directory.catalog_branches() |> Repo.one!()

    assert public_copy["data"] == derivative
    refute Map.has_key?(public_copy, "original")

    for business <- [ambiguous, color, unpublished_company] do
      assert {:ok, %{media: []}} =
               Organizations.get_branch(business.owner.id, business.org.id, business.branch.id)
    end

    assert :ok = Ecto.Migrator.down(Repo, target, migration, log: false)

    assert {:ok, %{media: [^previous_photo]}} =
             Organizations.get_branch(studio.owner.id, studio.org.id, studio.branch.id)

    [[^image]] =
      Repo.query!("SELECT original FROM #{prefix}.booking_media WHERE id::text=$1", [id]).rows
  end

  defp published_cover(studio, original, variants, slug, kind \\ "cover") do
    alias Ritmica.Publication.{Media, Page, Version}

    prefix = Ecto.get_meta(studio.branch, :prefix)
    org = studio.org.id

    page =
      Repo.insert!(
        %Page{organization_id: org, slug: slug, default_path: false, draft: %{}},
        prefix: prefix
      )

    media =
      Repo.insert!(
        struct!(
          Media,
          Map.merge(variants, %{form_id: page.id, kind: kind, original: original})
        ),
        prefix: prefix
      )

    version =
      Repo.insert!(
        %Version{
          organization_id: org,
          form_id: page.id,
          number: 1,
          draft_revision: 1,
          content: %{
            "branch_ids" => [studio.branch.id],
            "theme" => %{"background_mode" => "color", "media" => %{kind => %{"id" => media.id}}}
          }
        },
        prefix: prefix
      )

    Repo.update!(Ecto.Changeset.change(page, version_id: version.id))
    {prefix, media.id}
  end

  @tag :database
  test "additive availability storage keeps v25 routes and isolates legacy publication", %{
    migrations: migrations
  } do
    Ecto.Migrator.run(Repo, migrations, :up,
      to: 20_261_220_000_100,
      log: false,
      log_migrations_sql: false
    )

    old = seed_legacy_day(provisioned_business("old-calendar"))

    shared =
      seed_legacy_day(
        Ritmica.TestFixtures.business(Ritmica.TestFixtures.operator(), "public-calendar")
      )

    Ecto.Migrator.run(Repo, migrations, :up, all: true, log: false, log_migrations_sql: false)
    for _ <- 1..2, do: assert({:ok, _} = OrganizationMigrator.run())
    fresh = seed_day(Fixtures.provisioned_studio("fresh-calendar"))
    assert old.id == fresh.id

    for row <- [shared, old, fresh] do
      %{studio: studio, prefix: prefix, id: id} = row
      org = studio.org.id

      if prefix != "public",
        do:
          assert(
            [[25]] ==
              Repo.query!(
                "SELECT schema_version FROM platform.organization_routes WHERE organization_id=$1",
                [org]
              ).rows
          )

      assert {:ok, [_]} = Organizations.list_branches(studio.owner.id, org)

      for {table, field} <- [
            {"branches", "works"},
            {"branches", "translations"},
            {"services", "translations"},
            {"performers", "translations"},
            {"service_categories", "translations"},
            {"branches", "map_point"},
            {"services", "gallery_sources"},
            {"booking_media", "crop"}
          ] do
        assert [[true]] ==
                 Repo.query!(
                   "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema=$1 AND table_name=$2 AND column_name=$3)",
                   [prefix, table, field]
                 ).rows
      end

      for source <- ["services", "performers"] do
        assert [[true]] =
                 Repo.query!(
                   "SELECT booking_visible FROM #{prefix}.#{source} WHERE organization_id=$1",
                   [org]
                 ).rows
      end

      table = prefix <> ".availability_days"

      assert [[nil, nil]] =
               Repo.query!("SELECT built_revision,free FROM #{table} WHERE id=$1", [id]).rows

      assert :ok =
               Projection.perform(%Oban.Job{
                 args: %{"version" => 1, "id" => id, "revision" => 1, "organization_id" => org}
               })

      assert [[1, nil, nil]] =
               Repo.query!(
                 "SELECT projected_revision,built_revision,free FROM #{table} WHERE id=$1",
                 [id]
               ).rows

      Repo.query!(
        "UPDATE #{table} SET generation=coalesce(generation,gen_random_uuid()) WHERE id=$1",
        [id]
      )

      Repo.query!(
        "UPDATE #{table} SET built_generation=generation,built_revision=revision,format_version=2,
        company_generation=gen_random_uuid(),branch_generation=gen_random_uuid(),rule_generation=gen_random_uuid(),
        company_revision=1,branch_revision=1,rule_revision=1,working='{}',breaks='{}',free='{}',built_at=now() WHERE id=$1",
        [id]
      )

      assert :ok = Projection.publish(id, 1, [{60, 120}], prefix: prefix)

      assert [[[], 1, true, 1]] =
               Repo.query!(
                 "SELECT free,built_revision,generation=built_generation,cardinality(intervals) FROM #{table} WHERE id=$1",
                 [id]
               ).rows

      assert [] ==
               Repo.query!("SELECT free FROM #{table} WHERE day=$1", [Date.add(studio.day, 1)]).rows

      scopes = prefix <> ".availability_scopes"

      assert %{num_rows: 1} =
               Repo.query!(
                 "INSERT INTO #{scopes} (organization_id,first_day,last_day,next_day,pending_since) VALUES ($1,current_date,current_date+6,current_date,now())",
                 [org]
               )

      assert %{num_rows: 0} =
               Repo.query!(
                 "INSERT INTO #{scopes} (organization_id) VALUES ($1) ON CONFLICT DO NOTHING",
                 [org]
               )

      assert {:error, %Postgrex.Error{postgres: %{code: :check_violation}}} =
               Repo.query("UPDATE #{scopes} SET next_day=last_day+1")
    end
  end

  # Seed the historical columns without asking today's schemas to write future fields.
  defp seed_legacy_day(studio) do
    prefix = Ecto.get_meta(studio.branch, :prefix) || "public"

    Repo.query!(
      "INSERT INTO #{prefix}.services (organization_id,name,duration_minutes,inserted_at,updated_at) VALUES ($1,'Pilates',30,now(),now())",
      [studio.org.id]
    )

    [[id]] =
      Repo.query!(
        "INSERT INTO #{prefix}.performers (organization_id,name,inserted_at,updated_at) VALUES ($1,'Trainer',now(),now()) RETURNING id",
        [studio.org.id]
      ).rows

    Repo.query!(
      "INSERT INTO #{prefix}.performer_branches (organization_id,performer_id,branch_id) VALUES ($1,$2,$3)",
      [studio.org.id, id, studio.branch.id]
    )

    seed_day(Map.put(studio, :day, Date.add(Date.utc_today(), 7)), %{id: id})
  end

  defp seed_day(studio), do: seed_day(studio, Fixtures.performer(studio))

  defp seed_day(studio, person) do
    prefix = Ecto.get_meta(studio.branch, :prefix) || "public"

    [[id]] =
      Repo.query!(
        "INSERT INTO #{prefix}.availability_days (organization_id,branch_id,performer_id,day) VALUES ($1,$2,$3,$4) RETURNING id",
        [studio.org.id, studio.branch.id, person.id, studio.day]
      ).rows

    %{studio: studio, prefix: prefix, id: id}
  end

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

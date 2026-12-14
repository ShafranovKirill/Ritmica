defmodule Ritmica.Repo.Migrations.AddGroupSeriesDetails do
  use Ecto.Migration

  def up do
    alter table(:class_series, prefix: "public") do
      add :comment, :text
    end

    alter table(:class_sessions, prefix: "public") do
      add :room, :text
    end

    execute("""
    CREATE FUNCTION platform.apply_studio_v9(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      EXECUTE format('ALTER TABLE %I.class_series ADD COLUMN comment text', studio);
      EXECUTE format('ALTER TABLE %I.class_sessions ADD COLUMN room text', studio);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (9,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v9(bigint) FROM PUBLIC")

    execute(provision_trigger(9))
  end

  def down do
    execute("""
    DO $rollback$
    DECLARE
      studio text;
      has_data boolean;
    BEGIN
      FOR studio IN
        SELECT nspname FROM pg_namespace
        WHERE nspname = 'public' OR nspname ~ '^org_[0-9]+$'
        ORDER BY nspname
      LOOP
        IF EXISTS (
          SELECT 1 FROM information_schema.columns
          WHERE table_schema = studio AND table_name = 'class_series' AND column_name = 'comment'
        ) THEN
          EXECUTE format('LOCK TABLE %1$I.class_series, %1$I.class_sessions IN ACCESS EXCLUSIVE MODE', studio);
          EXECUTE format('SELECT EXISTS (SELECT 1 FROM %1$I.class_series WHERE comment IS NOT NULL)
            OR EXISTS (SELECT 1 FROM %1$I.class_sessions WHERE room IS NOT NULL)', studio) INTO has_data;
          IF has_data THEN
            RAISE EXCEPTION 'Cannot remove group scheduling details while % contains rooms or comments', studio;
          END IF;

          EXECUTE format('ALTER TABLE %I.class_series DROP COLUMN comment', studio);
          EXECUTE format('ALTER TABLE %I.class_sessions DROP COLUMN room', studio);
          IF studio <> 'public' THEN
            EXECUTE format('DELETE FROM %I.schema_migrations WHERE version=9', studio);
          END IF;
        END IF;
      END LOOP;

      UPDATE platform.organization_routes SET schema_version=8, migration_checked_at=clock_timestamp()
      WHERE schema_version=9;
    END $rollback$;
    """)

    execute(provision_trigger(8))
    execute("DROP FUNCTION platform.apply_studio_v9(bigint)")
  end

  defp provision_trigger(version) do
    upgrades =
      Enum.map_join(
        2..version,
        "\n",
        &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);"
      )

    """
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version=1 THEN
        #{upgrades}
        NEW.schema_version := #{version};
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """
  end
end

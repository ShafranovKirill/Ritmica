defmodule Ritmica.Repo.Migrations.AddScheduleSeriesKind do
  use Ecto.Migration

  @add_column """
  ALTER TABLE %1$I.class_series ADD COLUMN kind text NOT NULL DEFAULT 'group'
    CHECK (kind IN ('group','personal'))
  """

  def up do
    execute(String.replace(@add_column, "%1$I", "public"))

    execute("""
    CREATE FUNCTION platform.apply_studio_v11(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      EXECUTE format($ddl$#{@add_column}$ddl$, studio);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (11,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v11(bigint) FROM PUBLIC")
    execute(provision_trigger(11))
  end

  def down do
    execute("""
    DO $rollback$
    DECLARE
      studio text;
      has_data boolean;
    BEGIN
      FOR studio IN
        SELECT table_schema FROM information_schema.columns
        WHERE table_name = 'class_series' AND column_name = 'kind'
          AND (table_schema = 'public' OR table_schema ~ '^org_[0-9]+$')
        ORDER BY table_schema
      LOOP
        EXECUTE format('LOCK TABLE %I.class_series IN ACCESS EXCLUSIVE MODE', studio);
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I.class_series WHERE kind <> ''group'')', studio)
          INTO has_data;
        IF has_data THEN
          RAISE EXCEPTION 'Cannot remove group scheduling details while % contains personal schedules', studio;
        END IF;

        EXECUTE format('ALTER TABLE %I.class_series DROP COLUMN kind', studio);
        IF studio <> 'public' THEN
          EXECUTE format('DELETE FROM %I.schema_migrations WHERE version=11', studio);
        END IF;
      END LOOP;

      UPDATE platform.organization_routes SET schema_version=10, migration_checked_at=clock_timestamp()
      WHERE schema_version=11;
    END $rollback$;
    """)

    execute(provision_trigger(10))
    execute("DROP FUNCTION platform.apply_studio_v11(bigint)")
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

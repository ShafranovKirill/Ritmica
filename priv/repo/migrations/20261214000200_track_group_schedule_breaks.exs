defmodule Ritmica.Repo.Migrations.TrackGroupScheduleBreaks do
  use Ecto.Migration

  @add_column """
  ALTER TABLE %1$I.schedule_rules ADD COLUMN class_series_id bigint,
    ADD FOREIGN KEY (class_series_id, organization_id) REFERENCES %1$I.class_series(id, organization_id)
  """

  def up do
    execute(String.replace(@add_column, "%1$I", "public"))

    execute("""
    CREATE FUNCTION platform.apply_studio_v10(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      EXECUTE format($ddl$#{@add_column}$ddl$, studio);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (10,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v10(bigint) FROM PUBLIC")
    execute(provision_trigger(10))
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
        WHERE table_name = 'schedule_rules' AND column_name = 'class_series_id'
          AND (table_schema = 'public' OR table_schema ~ '^org_[0-9]+$')
        ORDER BY table_schema
      LOOP
        EXECUTE format('LOCK TABLE %I.schedule_rules IN ACCESS EXCLUSIVE MODE', studio);
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I.schedule_rules WHERE class_series_id IS NOT NULL)', studio)
          INTO has_data;
        IF has_data THEN
          RAISE EXCEPTION 'Cannot remove group scheduling details while % contains associated breaks', studio;
        END IF;

        EXECUTE format('ALTER TABLE %I.schedule_rules DROP COLUMN class_series_id', studio);
        IF studio <> 'public' THEN
          EXECUTE format('DELETE FROM %I.schema_migrations WHERE version=10', studio);
        END IF;
      END LOOP;

      UPDATE platform.organization_routes SET schema_version=9, migration_checked_at=clock_timestamp()
      WHERE schema_version=10;
    END $rollback$;
    """)

    execute(provision_trigger(9))
    execute("DROP FUNCTION platform.apply_studio_v10(bigint)")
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

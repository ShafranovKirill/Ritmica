defmodule Ritmica.Repo.Migrations.AddStudioBookingSeriesWeekdays do
  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION platform.apply_studio_v12(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      EXECUTE format('ALTER TABLE %I.booking_series_templates ADD COLUMN weekdays integer[] NOT NULL DEFAULT ''{}''', studio);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (12,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v12(bigint) FROM PUBLIC")
    execute(provision_trigger(12))
  end

  def down do
    execute("""
    DO $rollback$
    DECLARE
      studio text;
      has_weekdays boolean;
    BEGIN
      FOR studio IN
        SELECT table_schema FROM information_schema.columns
        WHERE table_name = 'booking_series_templates' AND column_name = 'weekdays'
          AND table_schema ~ '^org_[0-9]+$'
        ORDER BY table_schema
      LOOP
        EXECUTE format('LOCK TABLE %I.booking_series_templates IN ACCESS EXCLUSIVE MODE', studio);
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I.booking_series_templates WHERE cardinality(weekdays) > 0)', studio)
          INTO has_weekdays;
        IF has_weekdays THEN
          RAISE EXCEPTION 'Cannot remove weekdays while % contains templates with explicit weekdays', studio;
        END IF;

        EXECUTE format('ALTER TABLE %I.booking_series_templates DROP COLUMN weekdays', studio);
        EXECUTE format('DELETE FROM %I.schema_migrations WHERE version=12', studio);
      END LOOP;

      UPDATE platform.organization_routes SET schema_version=11, migration_checked_at=clock_timestamp()
      WHERE schema_version=12;
    END $rollback$;
    """)

    execute(provision_trigger(11))
    execute("DROP FUNCTION platform.apply_studio_v12(bigint)")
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

defmodule Ritmica.Repo.Migrations.RecurringSchedules do
  use Ecto.Migration

  def up do
    add_group_series_details()
    track_group_schedule_breaks()
    add_schedule_series_kind()
    add_booking_series_weekdays()
    add_studio_booking_series_weekdays()
  end

  defp add_group_series_details do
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

  @add_column """
  ALTER TABLE %1$I.schedule_rules ADD COLUMN class_series_id bigint,
    ADD FOREIGN KEY (class_series_id, organization_id) REFERENCES %1$I.class_series(id, organization_id)
  """

  defp track_group_schedule_breaks do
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

  @series_kind """
  ALTER TABLE %1$I.class_series ADD COLUMN kind text NOT NULL DEFAULT 'group'
    CHECK (kind IN ('group','personal'))
  """

  defp add_schedule_series_kind do
    execute(String.replace(@series_kind, "%1$I", "public"))

    execute("""
    CREATE FUNCTION platform.apply_studio_v11(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      EXECUTE format($ddl$#{@series_kind}$ddl$, studio);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (11,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v11(bigint) FROM PUBLIC")
    execute(provision_trigger(11))
  end

  defp add_booking_series_weekdays do
    alter table(:booking_series_templates) do
      add :weekdays, {:array, :integer}, null: false, default: []
    end
  end

  defp add_studio_booking_series_weekdays do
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
end

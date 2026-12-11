defmodule Ritmica.Repo.Migrations.AddBranchOpeningHours do
  use Ecto.Migration

  def up do
    execute("ALTER TABLE public.branches ADD COLUMN opening_hours jsonb")

    execute("""
    CREATE FUNCTION platform.apply_studio_v4(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      EXECUTE format('ALTER TABLE %I.branches ADD COLUMN opening_hours jsonb', studio);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (4, timezone(''UTC'', now()))', studio);
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v4(bigint) FROM PUBLIC")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        PERFORM platform.apply_studio_v2(NEW.organization_id);
        PERFORM platform.apply_studio_v3(NEW.organization_id);
        PERFORM platform.apply_studio_v4(NEW.organization_id);
        NEW.schema_version := 4;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END
    $$
    """)
  end

  def down,
    do: raise(Ecto.MigrationError, message: "preserve branch opening hours and studio histories")
end

defmodule Ritmica.Repo.Migrations.StudioV22CustomerCategoryDescription do
  use Ecto.Migration

  def up do
    patch = """
    EXECUTE format('ALTER TABLE %I.customer_categories ADD COLUMN description text', studio);
    """

    execute("""
    DO $$
    DECLARE studio text := 'public';
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v22(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (22,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v22(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..22, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 22;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down, do: raise(Ecto.MigrationError, message: "restore from backup or roll forward")
end

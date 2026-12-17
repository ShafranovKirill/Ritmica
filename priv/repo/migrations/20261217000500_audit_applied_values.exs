defmodule Ritmica.Repo.Migrations.AuditAppliedValues do
  use Ecto.Migration

  def up do
    # Retain change detection and the field allowlist. Existing events stay intact.
    patch = """
    SELECT pg_get_functiondef(format('%I.ritmica_capture_change()', studio)::regprocedure) INTO definition;
    IF position('''before'',before_row->k,''after'',after_row->k' IN definition) = 0 THEN
      RAISE EXCEPTION 'Unexpected audit value capture';
    END IF;
    EXECUTE replace(definition, '''before'',before_row->k,''after'',after_row->k', '''after'',after_row->k');
    """

    execute("""
    DO $$
    DECLARE studio text := 'public'; definition text;
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v19(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; definition text;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (19,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v19(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..19, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 19;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down,
    do: raise(Ecto.MigrationError, message: "previous values cannot be reconstructed")
end

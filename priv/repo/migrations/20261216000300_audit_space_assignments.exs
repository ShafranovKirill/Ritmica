defmodule Ritmica.Repo.Migrations.AuditSpaceAssignments do
  use Ecto.Migration

  def up do
    # Keep every existing redaction rule. Only expose the numeric space reference.
    patch = """
    SELECT pg_get_functiondef(format('%I.ritmica_capture_change()', studio)::regprocedure) INTO definition;
    IF position('''attendance'',''seats''' IN definition) = 0 THEN
      RAISE EXCEPTION 'Unexpected audit field list';
    END IF;
    EXECUTE replace(definition, '''attendance'',''seats''', '''attendance'',''seats'',''space_id''');
    """

    execute("""
    DO $$
    DECLARE studio text := 'public'; definition text;
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v15(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; definition text;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (15,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v15(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..15, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 15;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down,
    do: raise(Ecto.MigrationError, message: "retain branch space assignments")
end

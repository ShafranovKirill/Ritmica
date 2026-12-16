defmodule Ritmica.Repo.Migrations.AssignSpaces do
  use Ecto.Migration

  def up do
    definitions = [
      "ALTER TABLE %1$I.class_sessions DROP COLUMN room",
      "ALTER TABLE %1$I.bookings ADD CONSTRAINT inherit_session_space CHECK (session_id IS NULL OR space_id IS NULL)"
    ]

    [drop, inherit] = definitions

    ddl =
      for table <- ~w(class_sessions bookings booking_reservations),
          sql <- [
            "ALTER TABLE %1$I.#{table} ADD COLUMN space_id bigint, ADD FOREIGN KEY (space_id, organization_id, branch_id) REFERENCES %1$I.branch_spaces(id, organization_id, branch_id)",
            "CREATE INDEX #{table}_space_period ON %1$I.#{table} (organization_id, branch_id, space_id, starts_at, ends_at) WHERE space_id IS NOT NULL"
          ],
          do: sql

    definitions = [drop | ddl] ++ [inherit]
    Enum.each(definitions, &execute(String.replace(&1, "%1$I", "public")))
    ddl = Enum.map_join(definitions, "\n", &"EXECUTE format($ddl$#{&1}$ddl$, studio);")

    execute("""
    CREATE FUNCTION platform.apply_studio_v14(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      #{ddl}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (14,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v14(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..14, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 14;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down,
    do: raise(Ecto.MigrationError, message: "retain branch space assignments")
end

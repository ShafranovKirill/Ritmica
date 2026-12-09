defmodule Ritmica.Repo.Migrations.CoordinateOrganizationStorage do
  use Ecto.Migration

  def up do
    execute("SET LOCAL lock_timeout = '5s'")

    execute("""
    ALTER TABLE platform.organization_routes
      ADD COLUMN migration_error text,
      ADD COLUMN migration_checked_at timestamptz
    """)

    execute("""
    CREATE TABLE platform.organization_transfers (
      id uuid PRIMARY KEY,
      organization_id bigint NOT NULL REFERENCES platform.organization_routes(organization_id),
      generation bigint NOT NULL,
      schema_version bigint NOT NULL,
      revision text NOT NULL,
      backup_reference text NOT NULL,
      host text NOT NULL,
      phase text NOT NULL CHECK (phase IN ('paused', 'verified', 'switched', 'cancelled')),
      paused_at timestamptz NOT NULL DEFAULT clock_timestamp(),
      verified_at timestamptz,
      opened_at timestamptz,
      report jsonb
    )
    """)

    execute("""
    CREATE UNIQUE INDEX organization_transfer_in_progress
    ON platform.organization_transfers (organization_id)
    WHERE phase IN ('paused', 'verified')
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v2(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE
      studio text := 'org_' || org_id;
    BEGIN
      EXECUTE format('CREATE INDEX bookings_studio_starts_at ON %I.bookings (starts_at, id)', studio);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (2, timezone(''UTC'', now()))', studio);
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v2(bigint) FROM PUBLIC")

    # The existing provisioner updates the route in the transaction that creates the
    # schema. The same migration runs before a freshly provisioned studio is visible.
    execute("""
    CREATE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        PERFORM platform.apply_studio_v2(NEW.organization_id);
        NEW.schema_version := 2;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.upgrade_on_provision() FROM PUBLIC")

    execute("""
    CREATE TRIGGER upgrade_on_provision BEFORE UPDATE OF source ON platform.organization_routes
    FOR EACH ROW WHEN (OLD.source = 'legacy' AND NEW.source = 'studio')
    EXECUTE FUNCTION platform.upgrade_on_provision()
    """)
  end

  def down do
    raise Ecto.MigrationError, message: "preserve studio migration histories and transfer records"
  end
end

defmodule Ritmica.Repo.Migrations.BookingVisibility do
  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION platform.install_booking_visibility(studio text) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    BEGIN
      EXECUTE format('ALTER TABLE %I.services ADD COLUMN IF NOT EXISTS booking_visible boolean NOT NULL DEFAULT true', studio);
      EXECUTE format('ALTER TABLE %I.performers ADD COLUMN IF NOT EXISTS booking_visible boolean NOT NULL DEFAULT true', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.install_booking_visibility(text) FROM PUBLIC")
    execute("SELECT platform.install_booking_visibility('public')")

    execute("""
    DO $$ DECLARE route record;
    BEGIN
      FOR route IN SELECT organization_id FROM platform.organization_routes WHERE schema_version >= 25 FOR UPDATE LOOP
        PERFORM platform.install_booking_visibility('org_' || route.organization_id);
      END LOOP;
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.ensure_booking_visibility() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      PERFORM platform.install_booking_visibility('org_' || NEW.organization_id);
      RETURN NEW;
    END $$
    """)

    execute("""
    CREATE TRIGGER ensure_booking_visibility AFTER UPDATE OF schema_version, source
    ON platform.organization_routes FOR EACH ROW WHEN (NEW.schema_version >= 25)
    EXECUTE FUNCTION platform.ensure_booking_visibility()
    """)
  end

  def down, do: raise(Ecto.MigrationError, message: "retain visibility on application rollback")
end

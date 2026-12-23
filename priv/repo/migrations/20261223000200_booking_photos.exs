defmodule Ritmica.Repo.Migrations.BookingPhotos do
  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION platform.install_booking_photos(studio text) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    BEGIN
      EXECUTE format('ALTER TABLE %I.branches ADD COLUMN IF NOT EXISTS map_point jsonb,
        ADD COLUMN IF NOT EXISTS works jsonb', studio);
      EXECUTE format('ALTER TABLE %I.services ADD COLUMN IF NOT EXISTS gallery_sources jsonb', studio);
      EXECUTE format('ALTER TABLE %I.booking_media ADD COLUMN IF NOT EXISTS crop jsonb', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.install_booking_photos(text) FROM PUBLIC")
    execute("SELECT platform.install_booking_photos('public')")

    execute("""
    DO $$ DECLARE route record;
    BEGIN
      FOR route IN SELECT organization_id FROM platform.organization_routes WHERE schema_version >= 25 FOR UPDATE LOOP
        PERFORM platform.install_booking_photos('org_' || route.organization_id);
      END LOOP;
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.ensure_booking_photos() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      PERFORM platform.install_booking_photos('org_' || NEW.organization_id);
      RETURN NEW;
    END $$
    """)

    execute("""
    CREATE TRIGGER ensure_booking_photos AFTER UPDATE OF schema_version, source
    ON platform.organization_routes FOR EACH ROW WHEN (NEW.schema_version >= 25)
    EXECUTE FUNCTION platform.ensure_booking_photos()
    """)
  end

  def down, do: raise(Ecto.MigrationError, message: "retain originals on application rollback")
end

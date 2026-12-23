defmodule Ritmica.Repo.Migrations.BookingSocialLinks do
  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION platform.install_booking_social_links(studio text) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    BEGIN
      EXECUTE format('ALTER TABLE %I.branches ADD COLUMN IF NOT EXISTS instagram_url text,
        ADD COLUMN IF NOT EXISTS vk_url text,
        ADD COLUMN IF NOT EXISTS telegram_url text,
        ADD COLUMN IF NOT EXISTS yandex_url text', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.install_booking_social_links(text) FROM PUBLIC")
    execute("SELECT platform.install_booking_social_links('public')")

    execute("""
    DO $$ DECLARE route record;
    BEGIN
      FOR route IN SELECT organization_id FROM platform.organization_routes WHERE schema_version >= 25 FOR UPDATE LOOP
        PERFORM platform.install_booking_social_links('org_' || route.organization_id);
      END LOOP;
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.ensure_booking_social_links() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      PERFORM platform.install_booking_social_links('org_' || NEW.organization_id);
      RETURN NEW;
    END $$
    """)

    execute("""
    CREATE TRIGGER ensure_booking_social_links AFTER UPDATE OF schema_version, source
    ON platform.organization_routes FOR EACH ROW WHEN (NEW.schema_version >= 25)
    EXECUTE FUNCTION platform.ensure_booking_social_links()
    """)
  end

  def down, do: raise(Ecto.MigrationError, message: "retain links on application rollback")
end

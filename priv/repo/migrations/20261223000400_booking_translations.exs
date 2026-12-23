defmodule Ritmica.Repo.Migrations.BookingTranslations do
  use Ecto.Migration

  def up do
    alter table(:organizations) do
      add :booking_english, :boolean
      add :translations, :map, null: false, default: %{"ru" => %{}, "en" => %{}}
    end

    execute("""
    CREATE FUNCTION platform.install_booking_translations(studio text) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE relation text;
    BEGIN
      FOREACH relation IN ARRAY ARRAY['services','performers','branches','service_categories'] LOOP
        EXECUTE format('ALTER TABLE %I.%I ADD COLUMN IF NOT EXISTS translations jsonb NOT NULL DEFAULT %L::jsonb', studio, relation, '{"ru":{},"en":{}}');
      END LOOP;
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.install_booking_translations(text) FROM PUBLIC")
    execute("SELECT platform.install_booking_translations('public')")

    execute("""
    DO $$ DECLARE route record;
    BEGIN
      FOR route IN SELECT organization_id FROM platform.organization_routes WHERE schema_version >= 25 FOR UPDATE LOOP
        PERFORM platform.install_booking_translations('org_' || route.organization_id);
      END LOOP;
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.ensure_booking_translations() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      PERFORM platform.install_booking_translations('org_' || NEW.organization_id);
      RETURN NEW;
    END $$
    """)

    execute("""
    CREATE TRIGGER ensure_booking_translations AFTER UPDATE OF schema_version, source
    ON platform.organization_routes FOR EACH ROW WHEN (NEW.schema_version >= 25)
    EXECUTE FUNCTION platform.ensure_booking_translations()
    """)
  end

  def down, do: raise(Ecto.MigrationError, message: "retain translations on application rollback")
end

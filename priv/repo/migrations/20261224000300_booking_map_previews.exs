defmodule Ritmica.Repo.Migrations.BookingMapPreviews do
  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION platform.install_branch_map_previews(studio text) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE role_name text;
    BEGIN
      IF to_regclass(format('%I.branches', studio)) IS NULL THEN
        RETURN;
      END IF;

      EXECUTE format('CREATE TABLE IF NOT EXISTS %1$I.branch_map_previews (
        branch_id bigint PRIMARY KEY REFERENCES %1$I.branches(id) ON DELETE CASCADE,
        point jsonb NOT NULL,
        webp bytea NOT NULL CHECK (octet_length(webp) BETWEEN 1 AND 102400)
      )', studio);

      FOR role_name IN
        SELECT grantee FROM information_schema.role_table_grants
        WHERE table_schema = studio AND table_name = 'branches' AND privilege_type = 'INSERT'
      LOOP
        EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON %I.branch_map_previews TO %I', studio, role_name);
      END LOOP;
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.install_branch_map_previews(text) FROM PUBLIC")
    execute("SELECT platform.install_branch_map_previews('public')")

    execute("""
    DO $$ DECLARE route record;
    BEGIN
      FOR route IN SELECT organization_id FROM platform.organization_routes WHERE schema_version >= 1 FOR UPDATE LOOP
        PERFORM platform.install_branch_map_previews('org_' || route.organization_id);
      END LOOP;
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.ensure_branch_map_previews() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      PERFORM platform.install_branch_map_previews('org_' || NEW.organization_id);
      RETURN NEW;
    END $$
    """)

    execute("""
    CREATE TRIGGER ensure_branch_map_previews AFTER UPDATE OF schema_version, source
    ON platform.organization_routes FOR EACH ROW WHEN (NEW.schema_version >= 1)
    EXECUTE FUNCTION platform.ensure_branch_map_previews()
    """)
  end

  def down, do: raise(Ecto.MigrationError, message: "retain map previews on application rollback")
end

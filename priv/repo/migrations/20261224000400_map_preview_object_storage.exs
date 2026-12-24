defmodule Ritmica.Repo.Migrations.MapPreviewObjectStorage do
  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION platform.install_map_preview_storage(studio text) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE
      previews regclass := to_regclass(format('%I.branch_map_previews', studio));
      grant_row record;
    BEGIN
      IF previews IS NULL THEN
        RETURN;
      END IF;

      EXECUTE format('ALTER TABLE %s ADD COLUMN IF NOT EXISTS storage_version uuid,
        ALTER COLUMN webp DROP NOT NULL', previews);

      IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = previews
        AND conname = 'branch_map_previews_has_content') THEN
        EXECUTE format('ALTER TABLE %s ADD CONSTRAINT branch_map_previews_has_content
          CHECK (webp IS NOT NULL OR storage_version IS NOT NULL)', previews);
      END IF;

      FOR grant_row IN
        SELECT roles.rolname, acl.privilege_type
        FROM pg_class branches
        CROSS JOIN LATERAL aclexplode(branches.relacl) acl
        JOIN pg_roles roles ON roles.oid = acl.grantee
        WHERE branches.oid = to_regclass(format('%I.branches', studio))
          AND acl.privilege_type IN ('SELECT', 'INSERT', 'UPDATE', 'DELETE')
      LOOP
        EXECUTE format('GRANT %s ON %s TO %I', grant_row.privilege_type, previews, grant_row.rolname);
      END LOOP;
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.install_map_preview_storage(text) FROM PUBLIC")
    each_studio("PERFORM platform.install_map_preview_storage(studio);")

    execute("""
    CREATE FUNCTION platform.ensure_map_preview_storage() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      PERFORM platform.install_map_preview_storage('org_' || NEW.organization_id);
      RETURN NEW;
    END $$
    """)

    # PostgreSQL calls same-event triggers in name order. Install the table first.
    execute("""
    CREATE TRIGGER ensure_branch_map_previews_storage AFTER UPDATE OF schema_version, source
    ON platform.organization_routes FOR EACH ROW WHEN (NEW.schema_version >= 1)
    EXECUTE FUNCTION platform.ensure_map_preview_storage()
    """)
  end

  def down do
    each_studio("""
    IF to_regclass(format('%I.branch_map_previews', studio)) IS NOT NULL THEN
      EXECUTE format('ALTER TABLE %I.branch_map_previews ALTER COLUMN webp SET NOT NULL,
        DROP CONSTRAINT branch_map_previews_has_content, DROP COLUMN storage_version', studio);
    END IF;
    """)

    execute("DROP TRIGGER ensure_branch_map_previews_storage ON platform.organization_routes")
    execute("DROP FUNCTION platform.ensure_map_preview_storage()")
    execute("DROP FUNCTION platform.install_map_preview_storage(text)")
  end

  defp each_studio(command) do
    execute("""
    DO $$ DECLARE route record; studio text := 'public';
    BEGIN
      #{command}
      FOR route IN SELECT organization_id FROM platform.organization_routes WHERE schema_version >= 1 FOR UPDATE LOOP
        studio := 'org_' || route.organization_id;
        #{command}
      END LOOP;
    END $$
    """)
  end
end

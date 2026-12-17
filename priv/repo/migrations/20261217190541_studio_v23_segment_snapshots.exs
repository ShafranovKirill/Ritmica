defmodule Ritmica.Repo.Migrations.StudioV23SegmentSnapshots do
  use Ecto.Migration

  def up do
    patch = """
    EXECUTE format($ddl$
      ALTER TABLE %1$I.customer_segments ADD COLUMN enabled boolean NOT NULL DEFAULT true,
        ADD COLUMN calculated_at timestamp without time zone;
      CREATE TABLE %1$I.segment_members (
        organization_id bigint NOT NULL,
        segment_id bigint NOT NULL,
        customer_id bigint NOT NULL,
        PRIMARY KEY (organization_id,segment_id,customer_id),
        FOREIGN KEY (organization_id,segment_id) REFERENCES %1$I.customer_segments(organization_id,id) ON DELETE CASCADE,
        FOREIGN KEY (organization_id,customer_id) REFERENCES %1$I.customers(organization_id,id) ON DELETE CASCADE
      );
      CREATE INDEX segment_members_customer ON %1$I.segment_members(organization_id,customer_id);
    $ddl$,studio);
    FOR role_name IN SELECT grantee FROM information_schema.role_table_grants
      WHERE table_schema=studio AND table_name='customer_segments' AND privilege_type='INSERT' LOOP
      EXECUTE format('GRANT SELECT,INSERT,UPDATE,DELETE ON %I.segment_members TO %I',studio,role_name);
    END LOOP;
    """

    execute("""
    DO $$
    DECLARE studio text := 'public'; role_name text;
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v23(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; role_name text;
    BEGIN
      #{patch}
      EXECUTE format('ALTER TABLE %I.segment_members ADD CONSTRAINT studio_owner CHECK (organization_id = %s)',studio,org_id);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (23,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v23(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..23, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 23;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down, do: raise(Ecto.MigrationError, message: "restore from backup or roll forward")
end

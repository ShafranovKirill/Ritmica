defmodule Ritmica.Repo.Migrations.UnifiedLoyalty do
  use Ecto.Migration

  def up do
    patch = """
    FOREACH tab IN ARRAY ARRAY['promotions','benefit_types'] LOOP
      EXECUTE format('ALTER TABLE %I.%I ADD COLUMN disabled_branch_ids bigint[]',studio,tab);
      EXECUTE format($sql$
        UPDATE %1$I.%2$I t SET disabled_branch_ids = ARRAY(
          SELECT b.id FROM %1$I.branches b WHERE b.organization_id=t.organization_id
            AND cardinality(t.branch_ids)>0 AND NOT b.id=ANY(t.branch_ids) ORDER BY b.id
        ) WHERE t.owner_branch_id IS NULL
          AND NOT EXISTS (SELECT FROM unnest(t.branch_ids) AS old(id)
            WHERE NOT EXISTS (SELECT FROM %1$I.branches b WHERE b.id=old.id AND b.organization_id=t.organization_id))
      $sql$,studio,tab);
    END LOOP;
    """

    execute("""
    DO $$
    DECLARE studio text := 'public'; tab text;
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v17(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; tab text;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (17,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v17(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..17, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 17;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down,
    do: raise(Ecto.MigrationError, message: "retain loyalty snapshots")
end

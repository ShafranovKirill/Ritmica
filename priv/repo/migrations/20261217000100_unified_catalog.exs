defmodule Ritmica.Repo.Migrations.UnifiedCatalog do
  use Ecto.Migration

  def up do
    patch = """
    EXECUTE format('ALTER TABLE %I.services ADD COLUMN unified boolean NOT NULL DEFAULT false', studio);
    EXECUTE format('ALTER TABLE %I.service_categories ADD COLUMN unified boolean NOT NULL DEFAULT false', studio);
    EXECUTE format($sql$
      SELECT EXISTS (
        SELECT FROM %1$I.services s
        LEFT JOIN %1$I.service_categories c ON c.id=s.category_id
        WHERE s.owner_branch_id IS NULL AND (
          c.owner_branch_id IS NOT NULL OR s.price_max_minor IS NOT NULL OR
          EXISTS (SELECT FROM %1$I.offerings o WHERE o.service_id=s.id
            GROUP BY o.service_id HAVING count(DISTINCT o.price_minor)>1 OR
              bool_or(o.currency <> 'RUB' OR coalesce(o.duration_minutes,s.duration_minutes) <> s.duration_minutes
                OR (s.price_min_minor <> 0 AND o.price_minor <> s.price_min_minor))) OR
          EXISTS (SELECT FROM %1$I.service_branches a WHERE a.service_id=s.id AND a.active
            AND cardinality(c.branch_ids)>0 AND NOT a.branch_id=ANY(c.branch_ids))
        )
      )
    $sql$,studio) INTO blocked;
    IF NOT blocked THEN
      EXECUTE format($sql$
        UPDATE %1$I.service_categories SET unified=true WHERE owner_branch_id IS NULL;
        INSERT INTO %1$I.branch_category_settings(organization_id,category_id,branch_id,visible)
          SELECT c.organization_id,c.id,b.id,false FROM %1$I.service_categories c
          JOIN %1$I.branches b USING(organization_id)
          WHERE c.unified AND cardinality(c.branch_ids)>0 AND NOT b.id=ANY(c.branch_ids)
          ON CONFLICT (organization_id,branch_id,category_id) DO UPDATE SET visible=false;
        UPDATE %1$I.services s SET unified=true, price_min_minor=coalesce(
          (SELECT DISTINCT o.price_minor FROM %1$I.offerings o WHERE o.service_id=s.id),s.price_min_minor)
          WHERE owner_branch_id IS NULL;
        INSERT INTO %1$I.service_branches(organization_id,service_id,branch_id,active,visible)
          SELECT s.organization_id,s.id,b.id,true,false FROM %1$I.services s
          JOIN %1$I.branches b USING(organization_id) WHERE s.unified
          ON CONFLICT (organization_id,service_id,branch_id) DO NOTHING;
        UPDATE %1$I.service_branches a SET active=true,visible=false FROM %1$I.services s
          WHERE a.service_id=s.id AND s.unified AND NOT a.active;
      $sql$,studio);
    END IF;
    """

    execute("""
    DO $$
    DECLARE studio text := 'public'; blocked boolean;
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v16(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; blocked boolean;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (16,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v16(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..16, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 16;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down,
    do: raise(Ecto.MigrationError, message: "retain catalog snapshots")
end

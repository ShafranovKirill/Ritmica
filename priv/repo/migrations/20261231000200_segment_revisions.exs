defmodule Ritmica.Repo.Migrations.SegmentRevisions do
  use Ecto.Migration

  def up do
    # UPDATE OF also fires for equal values and for writers from the previous release.
    execute("""
    CREATE FUNCTION platform.revise_segment() RETURNS trigger
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    BEGIN
      NEW.snapshot_revision := CASE WHEN NEW.calculated_at IS NOT NULL THEN gen_random_uuid() END;
      RETURN NEW;
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.install_segment_revisions(studio text) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    BEGIN
      IF EXISTS (SELECT FROM pg_attribute
                 WHERE attrelid = format('%I.customer_segments', studio)::regclass
                   AND attname = 'snapshot_revision' AND NOT attisdropped) THEN
        RETURN;
      END IF;

      EXECUTE format('ALTER TABLE %I.customer_segments ADD COLUMN snapshot_revision uuid', studio);
      EXECUTE format('CREATE TRIGGER revise_segment BEFORE INSERT OR UPDATE OF calculated_at
                      ON %I.customer_segments FOR EACH ROW EXECUTE FUNCTION platform.revise_segment()', studio);
      -- The table is locked by ALTER until commit. Technical backfill is not a user edit.
      EXECUTE format('ALTER TABLE %I.customer_segments DISABLE TRIGGER capture_business_change', studio);
      EXECUTE format('UPDATE %I.customer_segments SET calculated_at = calculated_at
                      WHERE calculated_at IS NOT NULL', studio);
      EXECUTE format('ALTER TABLE %I.customer_segments ENABLE TRIGGER capture_business_change', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.install_segment_revisions(text) FROM PUBLIC")

    execute("""
    CREATE FUNCTION platform.ensure_segment_revisions() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      PERFORM platform.install_segment_revisions('org_' || NEW.organization_id);
      RETURN NEW;
    END $$
    """)

    execute("""
    CREATE TRIGGER ensure_segment_revisions AFTER UPDATE OF schema_version, source
    ON platform.organization_routes FOR EACH ROW WHEN (NEW.schema_version >= 23)
    EXECUTE FUNCTION platform.ensure_segment_revisions()
    """)

    execute("""
    DO $$ DECLARE route record;
    BEGIN
      PERFORM platform.install_segment_revisions('public');
      FOR route IN SELECT organization_id FROM platform.organization_routes
                   WHERE schema_version >= 23 ORDER BY organization_id FOR UPDATE LOOP
        PERFORM platform.install_segment_revisions('org_' || route.organization_id);
      END LOOP;
    END $$
    """)
  end

  def down do
    execute("DROP TRIGGER ensure_segment_revisions ON platform.organization_routes")

    execute("""
    DO $$ DECLARE studio text;
    BEGIN
      FOR studio IN SELECT 'public' UNION ALL
        SELECT 'org_' || organization_id FROM platform.organization_routes WHERE schema_version >= 23 LOOP
        EXECUTE format('DROP TRIGGER revise_segment ON %I.customer_segments', studio);
        EXECUTE format('ALTER TABLE %I.customer_segments DROP COLUMN snapshot_revision', studio);
      END LOOP;
    END $$
    """)

    execute("DROP FUNCTION platform.ensure_segment_revisions()")
    execute("DROP FUNCTION platform.install_segment_revisions(text)")
    execute("DROP FUNCTION platform.revise_segment()")
  end
end

defmodule Ritmica.Repo.Migrations.IndexAuditHistory do
  use Ecto.Migration

  def up do
    # Keep the captured operation intact. Both event sources expose the same
    # normalized fields even for records written before audit capture existed.
    patch = """
    EXECUTE format($ddl$
      ALTER TABLE %1$I.audit_events ADD COLUMN history_operation text GENERATED ALWAYS AS (
        COALESCE(operation, CASE
          WHEN action IN ('workplace.staff_login','workplace.login','identity.login','identity.client_login',
                          'xlsx.export_downloaded','report.export_downloaded') THEN NULL
          WHEN split_part(action,'.',2) IN ('created','issued','form_created','import_started','export_prepared') THEN 'insert'
          WHEN split_part(action,'.',2) = 'deleted' THEN 'delete'
          WHEN subject_id IS NOT NULL OR subject_key IS NOT NULL THEN 'update'
        END)
      ) STORED;
      ALTER TABLE %1$I.booking_events
        ADD COLUMN history_operation text GENERATED ALWAYS AS
          (CASE WHEN kind = 'confirmed' THEN 'insert' ELSE 'update' END) STORED,
        ADD COLUMN history_actor_id bigint GENERATED ALWAYS AS
          (CASE WHEN audit_initiator IS NULL THEN actor_id ELSE audit_actor_id END) STORED;

      CREATE INDEX audit_history_time ON %1$I.audit_events (organization_id, inserted_at, id);
      CREATE INDEX audit_history_actor ON %1$I.audit_events (organization_id, actor_id, inserted_at, id);
      CREATE INDEX audit_history_operation ON %1$I.audit_events (organization_id, history_operation, inserted_at, id);
      CREATE INDEX audit_history_type ON %1$I.audit_events (organization_id, subject_type, inserted_at, id);
      CREATE INDEX audit_history_key ON %1$I.audit_events (organization_id, subject_type, subject_key, inserted_at, id)
        WHERE subject_key IS NOT NULL;
      CREATE INDEX booking_history_actor ON %1$I.booking_events (organization_id, history_actor_id, inserted_at, id);
      CREATE INDEX booking_history_operation ON %1$I.booking_events (organization_id, history_operation, inserted_at, id);
      CREATE INDEX audit_history_anonymous ON %1$I.audit_events (organization_id, initiator) WHERE actor_id IS NULL;
      CREATE INDEX booking_history_anonymous ON %1$I.booking_events (organization_id, (coalesce(audit_initiator,initiative)))
        WHERE history_actor_id IS NULL;
    $ddl$,studio);
    """

    execute("""
    DO $$
    DECLARE studio text := 'public';
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v20(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (20,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v20(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..20, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 20;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down,
    do: raise(Ecto.MigrationError, message: "retain indexed audit projections")
end

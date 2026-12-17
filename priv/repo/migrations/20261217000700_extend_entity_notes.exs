defmodule Ritmica.Repo.Migrations.ExtendEntityNotes do
  use Ecto.Migration

  def up do
    patch = """
    EXECUTE format($ddl$
      ALTER TABLE %1$I.notes
        ADD COLUMN pass_id bigint,
        ADD COLUMN certificate_id bigint,
        ADD COLUMN revision integer NOT NULL DEFAULT 1,
        ADD COLUMN deleted_at timestamp without time zone,
        ADD FOREIGN KEY (organization_id,pass_id) REFERENCES %1$I.visit_passes(organization_id,id),
        ADD FOREIGN KEY (organization_id,certificate_id) REFERENCES %1$I.gift_certificates(organization_id,id),
        DROP CONSTRAINT one_note_subject,
        ADD CONSTRAINT one_note_subject CHECK (num_nonnulls(branch_id,performer_id,service_id,
          customer_id,booking_id,session_id,series_id,pass_id,certificate_id) = 1);
      CREATE INDEX notes_pass ON %1$I.notes (organization_id,pass_id,id) WHERE pass_id IS NOT NULL;
      CREATE INDEX notes_certificate ON %1$I.notes (organization_id,certificate_id,id) WHERE certificate_id IS NOT NULL;
      CREATE INDEX passes_customer ON %1$I.visit_passes (organization_id,customer_id,id);
      CREATE INDEX certificates_customer ON %1$I.gift_certificates (organization_id,customer_id,id);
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
    CREATE FUNCTION platform.apply_studio_v21(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (21,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v21(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..21, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 21;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down,
    do: raise(Ecto.MigrationError, message: "retain entity notes")
end

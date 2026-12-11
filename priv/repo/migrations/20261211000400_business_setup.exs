defmodule Ritmica.Repo.Migrations.BusinessSetup do
  use Ecto.Migration

  def up do
    changes = [
      "ALTER TABLE %1$I.performers ADD schedule_color text CHECK (schedule_color ~ '^#[0-9a-fA-F]{6}$')",
      "ALTER TABLE %1$I.visit_passes ADD benefit_type_id bigint, ADD benefit_kind varchar NOT NULL DEFAULT 'pass' CHECK (benefit_kind='pass'), ADD FOREIGN KEY (organization_id,benefit_type_id,benefit_kind) REFERENCES %1$I.benefit_types(organization_id,id,kind)",
      "ALTER TABLE %1$I.services ADD active_pass_only boolean NOT NULL DEFAULT false"
    ]

    Enum.each(changes, &execute(String.replace(&1, "%1$I", "public")))
    ddl = Enum.map_join(changes, "\n", &"EXECUTE format($ddl$#{&1}$ddl$, studio);")

    execute("""
    CREATE FUNCTION platform.apply_studio_v6(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      #{ddl}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (6,timezone(''UTC'',now()))',studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v6(bigint) FROM PUBLIC")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version=1 THEN
        PERFORM platform.apply_studio_v2(NEW.organization_id);
        PERFORM platform.apply_studio_v3(NEW.organization_id);
        PERFORM platform.apply_studio_v4(NEW.organization_id);
        PERFORM platform.apply_studio_v5(NEW.organization_id);
        PERFORM platform.apply_studio_v6(NEW.organization_id);
        NEW.schema_version := 6;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down,
    do:
      raise(Ecto.MigrationError,
        message: "retain setup and issued pass data during compatibility period"
      )
end

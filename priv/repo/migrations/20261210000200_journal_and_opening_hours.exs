defmodule Ritmica.Repo.Migrations.JournalAndOpeningHours do
  use Ecto.Migration

  def up do
    create_journal_windows()
    add_branch_opening_hours()
  end

  defp create_journal_windows do
    definition = """
    CREATE TABLE %1$I.journal_windows (
      id bigserial PRIMARY KEY,
      organization_id bigint NOT NULL,
      branch_id bigint NOT NULL,
      performer_id bigint NOT NULL,
      kind text NOT NULL CHECK (kind IN ('open','closed','exact')),
      starts_at timestamp(6) NOT NULL,
      ends_at timestamp(6) NOT NULL CHECK (ends_at > starts_at),
      session_start timestamp(6),
      service_ids bigint[],
      series_key uuid NOT NULL,
      revision integer NOT NULL DEFAULT 1,
      CHECK ((kind = 'exact') = (session_start IS NOT NULL)),
      CHECK (session_start IS NULL OR (starts_at <= session_start AND session_start < ends_at)),
      CHECK (service_ids IS NULL OR cardinality(service_ids) > 0),
      FOREIGN KEY (performer_id, organization_id, branch_id)
        REFERENCES %1$I.performer_branches(performer_id, organization_id, branch_id)
    )
    """

    execute(String.replace(definition, "%1$I", "public"))

    index =
      "CREATE INDEX ON %1$I.journal_windows (organization_id, branch_id, performer_id, starts_at, ends_at)"

    execute(String.replace(index, "%1$I", "public"))

    runtime_role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [runtime_role])

    execute("GRANT SELECT, INSERT, UPDATE, DELETE ON public.journal_windows TO #{role}")
    execute("GRANT SELECT, USAGE ON SEQUENCE public.journal_windows_id_seq TO #{role}")

    execute("""
    CREATE FUNCTION platform.apply_studio_v3(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE
      studio text := 'org_' || org_id;
      grantee_name text;
    BEGIN
      EXECUTE format($ddl$#{definition}$ddl$, studio);
      EXECUTE format($ddl$#{index}$ddl$, studio);
      EXECUTE format('ALTER TABLE %I.journal_windows ADD CHECK (organization_id = %s)', studio, org_id);
      FOR grantee_name IN SELECT grantee FROM information_schema.role_table_grants
        WHERE table_schema = studio AND table_name = 'schedule_rules' AND privilege_type = 'INSERT'
      LOOP
        EXECUTE format('GRANT SELECT,INSERT,UPDATE,DELETE ON %I.journal_windows TO %I', studio, grantee_name);
        EXECUTE format('GRANT SELECT,USAGE ON SEQUENCE %I.journal_windows_id_seq TO %I', studio, grantee_name);
      END LOOP;
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (3, timezone(''UTC'', now()))', studio);
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v3(bigint) FROM PUBLIC")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        PERFORM platform.apply_studio_v2(NEW.organization_id);
        PERFORM platform.apply_studio_v3(NEW.organization_id);
        NEW.schema_version := 3;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END
    $$
    """)
  end

  defp add_branch_opening_hours do
    execute("ALTER TABLE public.branches ADD COLUMN opening_hours jsonb")

    execute("""
    CREATE FUNCTION platform.apply_studio_v4(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      EXECUTE format('ALTER TABLE %I.branches ADD COLUMN opening_hours jsonb', studio);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (4, timezone(''UTC'', now()))', studio);
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v4(bigint) FROM PUBLIC")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        PERFORM platform.apply_studio_v2(NEW.organization_id);
        PERFORM platform.apply_studio_v3(NEW.organization_id);
        PERFORM platform.apply_studio_v4(NEW.organization_id);
        NEW.schema_version := 4;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END
    $$
    """)
  end
end

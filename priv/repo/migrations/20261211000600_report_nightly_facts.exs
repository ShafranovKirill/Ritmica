defmodule Ritmica.Repo.Migrations.ReportNightlyFacts do
  use Ecto.Migration

  @definitions [
    """
    CREATE TABLE %1$I.report_nightly_facts (
      organization_id bigint NOT NULL REFERENCES public.organizations(id),
      branch_id bigint NOT NULL, kind text NOT NULL, day date NOT NULL,
      payload jsonb NOT NULL,
      PRIMARY KEY (organization_id,branch_id,kind,day)
    )
    """
  ]

  def up do
    Enum.each(@definitions, &execute(String.replace(&1, "%1$I", "public")))

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(coalesce($1,current_user))", [
        System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
      ])

    tables = ~w(report_nightly_facts)
    Enum.each(tables, &execute("GRANT SELECT,INSERT,UPDATE,DELETE ON public.#{&1} TO #{role}"))
    ddl = Enum.map_join(@definitions, "\n", &"EXECUTE format($ddl$#{&1}$ddl$, studio);")

    checks =
      Enum.map_join(
        tables,
        "\n",
        &"EXECUTE format('ALTER TABLE %I.#{&1} ADD CONSTRAINT studio_owner CHECK (organization_id = %s)',studio,org_id);"
      )

    grants =
      Enum.map_join(
        tables,
        "\n",
        &"EXECUTE format('GRANT SELECT,INSERT,UPDATE,DELETE ON %I.#{&1} TO %I', studio, role_name);"
      )

    execute("""
    CREATE FUNCTION platform.apply_studio_v8(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path=pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; role_name text;
    BEGIN
      #{ddl}
      #{checks}
      FOR role_name IN SELECT grantee FROM information_schema.role_table_grants
        WHERE table_schema=studio AND table_name='services' AND privilege_type='INSERT' LOOP
        #{grants}
      END LOOP;
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (8,timezone(''UTC'',now()))',studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v8(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..8, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version=1 THEN
        #{upgrades}
        NEW.schema_version := 8;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down,
    do:
      raise(Ecto.MigrationError,
        message: "retain report snapshots during compatibility period"
      )
end

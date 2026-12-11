defmodule Ritmica.Repo.Migrations.ReportBoards do
  use Ecto.Migration

  @definitions [
    "ALTER TABLE %1$I.customers ADD tags text[] NOT NULL DEFAULT '{}'",
    """
    CREATE TABLE %1$I.report_boards (
      id uuid PRIMARY KEY, organization_id bigint NOT NULL REFERENCES public.organizations(id),
      owner_id bigint NOT NULL REFERENCES public.accounts(id), name text NOT NULL CHECK(length(name) BETWEEN 1 AND 100),
      revision integer NOT NULL DEFAULT 1 CHECK(revision > 0),
      cards jsonb NOT NULL DEFAULT '[]', goals jsonb NOT NULL DEFAULT '[]', presets jsonb NOT NULL DEFAULT '{}',
      grants jsonb NOT NULL DEFAULT '{}', UNIQUE(organization_id,id)
    )
    """,
    """
    CREATE TABLE %1$I.report_board_views (
      organization_id bigint NOT NULL, board_id uuid NOT NULL, account_id bigint NOT NULL REFERENCES public.accounts(id),
      preset text, PRIMARY KEY(organization_id,board_id,account_id),
      FOREIGN KEY(organization_id,board_id) REFERENCES %1$I.report_boards(organization_id,id) ON DELETE CASCADE
    )
    """,
    """
    CREATE TABLE %1$I.report_exports (
      id uuid PRIMARY KEY, organization_id bigint NOT NULL REFERENCES public.organizations(id),
      actor_id bigint NOT NULL REFERENCES public.accounts(id), request jsonb NOT NULL, expires_at timestamptz NOT NULL,
      status text NOT NULL CHECK(status IN ('pending','ready','failed')), content bytea, error text,
      CHECK ((status='ready')=(content IS NOT NULL))
    )
    """,
    "CREATE TRIGGER capture_business_change AFTER INSERT OR UPDATE OR DELETE ON %1$I.report_boards FOR EACH ROW EXECUTE FUNCTION %1$I.ritmica_capture_change('report_board','owner_id')",
    "CREATE TRIGGER capture_business_change AFTER INSERT OR UPDATE OR DELETE ON %1$I.report_board_views FOR EACH ROW EXECUTE FUNCTION %1$I.ritmica_capture_change('report_board_view','account_id')"
  ]

  def up do
    Enum.each(@definitions, &execute(String.replace(&1, "%1$I", "public")))

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(coalesce($1,current_user))", [
        System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
      ])

    tables = ~w(report_boards report_board_views report_exports)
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
    CREATE FUNCTION platform.apply_studio_v7(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path=pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; role_name text;
    BEGIN
      #{ddl}
      #{checks}
      FOR role_name IN SELECT grantee FROM information_schema.role_table_grants
        WHERE table_schema=studio AND table_name='services' AND privilege_type='INSERT' LOOP
        #{grants}
      END LOOP;
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (7,timezone(''UTC'',now()))',studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v7(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..7, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version=1 THEN
        #{upgrades}
        NEW.schema_version := 7;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  def down,
    do:
      raise(Ecto.MigrationError,
        message: "retain report layouts and exports during compatibility period"
      )
end

defmodule Ritmica.Repo.Migrations.ReportsAndCounterparties do
  use Ecto.Migration

  def up do
    report_boards()
    flush()
    report_nightly_facts()
    add_director_names()
    flush()
    counterparties()
    counterparty_account_lifecycle()
    require_permanent_organization_mode()
  end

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

  defp report_boards do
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

  @nightly_facts [
    """
    CREATE TABLE %1$I.report_nightly_facts (
      organization_id bigint NOT NULL REFERENCES public.organizations(id),
      branch_id bigint NOT NULL, kind text NOT NULL, day date NOT NULL,
      payload jsonb NOT NULL,
      PRIMARY KEY (organization_id,branch_id,kind,day)
    )
    """
  ]

  defp report_nightly_facts do
    Enum.each(@nightly_facts, &execute(String.replace(&1, "%1$I", "public")))

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(coalesce($1,current_user))", [
        System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
      ])

    tables = ~w(report_nightly_facts)
    Enum.each(tables, &execute("GRANT SELECT,INSERT,UPDATE,DELETE ON public.#{&1} TO #{role}"))
    ddl = Enum.map_join(@nightly_facts, "\n", &"EXECUTE format($ddl$#{&1}$ddl$, studio);")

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

  defp add_director_names do
    alter table(:organization_profiles, prefix: "public") do
      add :director_last_name, :text
      add :director_first_name, :text
      add :director_patronymic, :text
    end
  end

  defp counterparties do
    create table(:counterparties, primary_key: false) do
      add :account_id, references(:accounts), primary_key: true

      for field <- [
            :owner_kind,
            :legal_name,
            :country,
            :tax_id,
            :phone,
            :director_last_name,
            :director_first_name,
            :director_patronymic
          ],
          do: add(field, :text)
    end

    alter table(:organization_profiles) do
      add :counterparty_id, references(:counterparties, column: :account_id)
    end

    execute """
    INSERT INTO public.counterparties(account_id)
    SELECT DISTINCT account_id FROM public.memberships WHERE role='owner' AND revoked_at IS NULL
    """

    execute """
    UPDATE public.organization_profiles p SET counterparty_id=m.account_id
    FROM (SELECT organization_id,min(account_id) AS account_id FROM public.memberships
          WHERE role='owner' AND revoked_at IS NULL GROUP BY organization_id HAVING count(*)=1) m
    WHERE p.organization_id=m.organization_id
    """

    execute """
    UPDATE public.counterparties c SET owner_kind=p.owner_kind,country=p.country,tax_id=p.tax_id,
      legal_name=CASE WHEN p.owner_kind='legal_entity' THEN p.name END,
      director_last_name=coalesce(p.director_last_name,split_part(trim(p.director),' ',1)),
      director_first_name=coalesce(p.director_first_name,split_part(trim(p.director),' ',2)),
      director_patronymic=coalesce(p.director_patronymic,substring(trim(p.director) from '^[^ ]+ +[^ ]+ +(.+)$'))
    FROM public.organization_profiles p WHERE p.counterparty_id=c.account_id
      AND (SELECT count(*) FROM public.organization_profiles q WHERE q.counterparty_id=c.account_id)=1
    """

    execute """
    CREATE FUNCTION platform.register_counterparty() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      INSERT INTO public.counterparties(account_id) VALUES(NEW.account_id) ON CONFLICT DO NOTHING;
      RETURN NEW;
    END $$
    """

    execute """
    CREATE TRIGGER register_owner AFTER INSERT OR UPDATE OF role,revoked_at ON public.memberships
      FOR EACH ROW WHEN (NEW.role='owner' AND NEW.revoked_at IS NULL)
      EXECUTE FUNCTION platform.register_counterparty()
    """

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(coalesce($1,current_user))", [
        System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
      ])

    execute("GRANT SELECT, INSERT, UPDATE ON public.counterparties TO #{role}")
  end

  defp counterparty_account_lifecycle do
    alter table(:organization_profiles) do
      modify :counterparty_id,
             references(:counterparties, column: :account_id, on_delete: :nilify_all),
             from: references(:counterparties, column: :account_id)
    end

    alter table(:counterparties) do
      modify :account_id, references(:accounts, on_delete: :delete_all),
        from: references(:accounts)
    end
  end

  defp require_permanent_organization_mode do
    execute("ALTER TABLE public.organizations ALTER COLUMN mode SET NOT NULL")

    execute("""
    CREATE FUNCTION platform.keep_organization_mode() RETURNS trigger
    LANGUAGE plpgsql AS $$
    BEGIN
      RAISE EXCEPTION 'organization mode is immutable' USING ERRCODE='23514';
    END $$
    """)

    execute("""
    CREATE TRIGGER keep_organization_mode BEFORE UPDATE OF mode ON public.organizations
      FOR EACH ROW WHEN (NEW.mode IS DISTINCT FROM OLD.mode)
      EXECUTE FUNCTION platform.keep_organization_mode()
    """)
  end
end

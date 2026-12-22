defmodule Ritmica.Repo.Migrations.OrganizationStorage do
  use Ecto.Migration

  def up do
    create_organization_routes()
    flush()
    provision_studios()
    flush()
    route_calendar_links()
  end

  defp create_organization_routes do
    execute("CREATE SCHEMA platform")

    execute("""
    CREATE TABLE platform.organization_routes (
      organization_id bigint PRIMARY KEY REFERENCES public.organizations(id) ON DELETE CASCADE,
      source text NOT NULL DEFAULT 'legacy' CHECK (source IN ('legacy', 'studio')),
      schema_version bigint CHECK (schema_version > 0),
      CHECK (source <> 'studio' OR schema_version IS NOT NULL)
    )
    """)

    execute("LOCK TABLE public.organizations IN SHARE ROW EXCLUSIVE MODE")

    execute("""
    INSERT INTO platform.organization_routes (organization_id)
    SELECT id FROM public.organizations
    """)

    execute("""
    CREATE FUNCTION platform.register_organization_route() RETURNS trigger
    LANGUAGE plpgsql SET search_path TO pg_catalog AS $$
    BEGIN
      INSERT INTO platform.organization_routes (organization_id) VALUES (NEW.id);
      RETURN NEW;
    END;
    $$
    """)

    execute("""
    CREATE TRIGGER register_organization_route
    AFTER INSERT ON public.organizations
    FOR EACH ROW EXECUTE FUNCTION platform.register_organization_route()
    """)
  end

  @baseline "../../../priv/organization_storage/v1.sql" |> Path.expand(__DIR__) |> File.read!()
  @owner_tables "../../../priv/organization_storage/tables.tsv"
                |> Path.expand(__DIR__)
                |> File.read!()
                |> String.split("\n", trim: true)
                |> Enum.map(&String.split(&1, "\t"))
                |> Enum.filter(fn [_, location, rule] ->
                  (location == "studio" and rule == "direct") or
                    (location == "split" and String.starts_with?(rule, "optional:"))
                end)
                |> Enum.map(&hd/1)

  defp provision_studios do
    alter table(:site_addresses) do
      add :permanent, :boolean, null: false, default: false
      add :check_job_id, :bigint
      add :check_attempt, :integer, null: false, default: 0
      add :check_requested_at, :utc_datetime_usec
      add :checked_at, :utc_datetime_usec
      add :check_reason, :string
    end

    alter table(:onboarding_drafts) do
      add :studio_branch_id, :bigint
      add :finish_fingerprint, :binary
    end

    create unique_index(:site_addresses, [:organization_id],
             where: "permanent",
             name: :site_addresses_one_permanent
           )

    create constraint(:site_addresses, :site_addresses_permanent_subdomain,
             check:
               "NOT permanent OR (kind = 'subdomain' AND host = lower(host) AND host !~ '[.]$')"
           )

    execute("""
    CREATE FUNCTION platform.protect_permanent_address() RETURNS trigger
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    BEGIN
      IF TG_OP = 'DELETE' THEN
        IF OLD.permanent THEN
          RAISE EXCEPTION 'a permanent address cannot be deleted' USING ERRCODE = '23514';
        END IF;
        RETURN OLD;
      END IF;

      IF OLD.permanent AND
         ROW(NEW.host, NEW.organization_id, NEW.kind, NEW.permanent) IS DISTINCT FROM
         ROW(OLD.host, OLD.organization_id, OLD.kind, OLD.permanent) THEN
        RAISE EXCEPTION 'a permanent address cannot change' USING ERRCODE = '23514';
      END IF;
      RETURN NEW;
    END
    $$
    """)

    execute("""
    CREATE TRIGGER protect_permanent_address BEFORE UPDATE OR DELETE ON public.site_addresses
      FOR EACH ROW EXECUTE FUNCTION platform.protect_permanent_address();
    """)

    execute("""
    CREATE FUNCTION platform.require_permanent_address() RETURNS trigger
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    BEGIN
      IF NEW.source = 'studio' AND NOT EXISTS (
        SELECT 1 FROM public.site_addresses WHERE organization_id = NEW.organization_id AND permanent
      ) THEN
        RAISE EXCEPTION 'studio requires a permanent address' USING ERRCODE = '23514';
      END IF;
      RETURN NULL;
    END
    $$
    """)

    execute("""
    CREATE CONSTRAINT TRIGGER require_permanent_address AFTER INSERT OR UPDATE OF source
      ON platform.organization_routes DEFERRABLE INITIALLY DEFERRED
      FOR EACH ROW EXECUTE FUNCTION platform.require_permanent_address();
    """)

    execute("""
    ALTER TABLE platform.organization_routes
      ADD COLUMN created_in xid8,
      ADD COLUMN lock_placeholder boolean NOT NULL DEFAULT false CHECK (NOT lock_placeholder)
    """)

    execute("""
    CREATE OR REPLACE FUNCTION platform.register_organization_route() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
    BEGIN
      INSERT INTO platform.organization_routes (organization_id, created_in)
        VALUES (NEW.id, pg_current_xact_id());
      RETURN NEW;
    END
    $$
    """)

    flush()

    # Match the role configured for the release's runtime connection. The owner
    # remains the migration role. Development uses one role for both.
    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])

    statements =
      @baseline
      |> String.split("\n-- statement\n")
      |> Enum.map_join("\n", &"EXECUTE replace($ddl$#{&1}$ddl$, '__studio__', studio);")

    owner_checks =
      Enum.map_join(@owner_tables, "\n", fn table ->
        """
        EXECUTE format('ALTER TABLE %I.#{table} ADD CONSTRAINT studio_owner
          CHECK (organization_id IS NOT NULL AND organization_id = %s)', studio, org_id);
        """
      end)

    execute("""
    CREATE FUNCTION platform.provision_studio(org_id bigint) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $provision$
    DECLARE
      studio text := 'org_' || org_id;
    BEGIN
      IF org_id <= 0 OR NOT EXISTS (
        SELECT 1 FROM public.organizations o
        JOIN platform.organization_routes r ON r.organization_id = o.id
        JOIN public.site_addresses a ON a.organization_id = o.id AND a.permanent
        WHERE o.id = org_id AND r.source = 'legacy' AND r.schema_version IS NULL
          AND r.created_in = pg_current_xact_id()
      ) THEN
        RAISE EXCEPTION 'only a new organization with a permanent address can be provisioned'
          USING ERRCODE = '23514';
      END IF;

      #{statements}
      #{owner_checks}

      EXECUTE format('CREATE TABLE %I.schema_migrations
        (version bigint PRIMARY KEY, inserted_at timestamp(0) without time zone)', studio);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (1, timezone(''UTC'', now()))', studio);
      EXECUTE format('GRANT USAGE ON SCHEMA %I TO %I', studio, session_user);
      EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA %I TO %I',
        studio, session_user);
      EXECUTE format('REVOKE INSERT, UPDATE, DELETE ON %I.schema_migrations FROM %I',
        studio, session_user);
      EXECUTE format('GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA %I TO %I',
        studio, session_user);

      UPDATE platform.organization_routes SET source = 'studio', schema_version = 1
        WHERE organization_id = org_id;
      RETURN 1;
    END
    $provision$
    """)

    execute("REVOKE ALL ON FUNCTION platform.provision_studio(bigint) FROM PUBLIC")
    execute("GRANT USAGE ON SCHEMA platform TO #{role}")
    execute("GRANT SELECT, UPDATE (lock_placeholder) ON platform.organization_routes TO #{role}")
    execute("GRANT EXECUTE ON FUNCTION platform.provision_studio(bigint) TO #{role}")
  end

  defp route_calendar_links do
    execute("LOCK TABLE public.calendar_links IN SHARE ROW EXCLUSIVE MODE")

    execute("""
    CREATE TABLE platform.calendar_link_routes (
      organization_id bigint NOT NULL REFERENCES platform.organization_routes(organization_id)
        ON DELETE CASCADE,
      link_id bigint NOT NULL,
      token_hash bytea NOT NULL UNIQUE,
      qualify_uids boolean NOT NULL,
      PRIMARY KEY (organization_id, link_id)
    )
    """)

    execute("""
    INSERT INTO platform.calendar_link_routes (organization_id, link_id, token_hash, qualify_uids)
    SELECT organization_id, id, token_hash, false FROM public.calendar_links
    """)

    flush()
    runtime_role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [runtime_role])

    execute("GRANT SELECT, INSERT, UPDATE, DELETE ON platform.calendar_link_routes TO #{role}")
  end
end

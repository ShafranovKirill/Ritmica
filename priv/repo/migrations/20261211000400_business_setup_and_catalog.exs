defmodule Ritmica.Repo.Migrations.BusinessSetupAndCatalog do
  use Ecto.Migration

  def up do
    expand_master_pro_catalog()
    owner_setup()
    business_setup()
  end

  # Execute identical definitions in shared storage and in each routed studio.
  @definitions [
    """
    ALTER TABLE %1$I.branches
      ADD booking_visible boolean NOT NULL DEFAULT true,
      ADD landmarks text, ADD directions text, ADD map_url text,
      ADD media jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(media)='array')
    """,
    """
    ALTER TABLE %1$I.service_categories
      ADD format text CHECK (format IN ('individual','group')),
      ADD color text, ADD internal_description text
    """,
    """
    UPDATE %1$I.service_categories c SET format = types.format
    FROM (SELECT organization_id,category_id,min(service_type) AS format FROM %1$I.services
      GROUP BY organization_id,category_id HAVING count(DISTINCT service_type)=1
        AND bool_and(service_type IN ('individual','group'))) types
    WHERE (c.organization_id,c.id)=(types.organization_id,types.category_id)
    """,
    """
    ALTER TABLE %1$I.services ADD preparation text, ADD schedule_color text,
      ADD payment_modes text[] CHECK (payment_modes <@ ARRAY['online','onsite','pass']::text[]),
      ADD gallery jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(gallery)='array'),
      ADD booking_policy jsonb CHECK (jsonb_typeof(booking_policy)='object')
    """,
    """
    ALTER TABLE %1$I.benefit_types ADD UNIQUE (organization_id,id,kind)
    """,
    """
    CREATE TABLE %1$I.service_pass_types (
      organization_id bigint NOT NULL, service_id bigint NOT NULL, benefit_type_id bigint NOT NULL,
      kind varchar NOT NULL DEFAULT 'pass' CHECK (kind='pass'),
      PRIMARY KEY (organization_id,service_id,benefit_type_id),
      FOREIGN KEY (organization_id,service_id) REFERENCES %1$I.services(organization_id,id) ON DELETE CASCADE,
      FOREIGN KEY (organization_id,benefit_type_id,kind) REFERENCES %1$I.benefit_types(organization_id,id,kind) ON DELETE CASCADE
    )
    """,
    """
    CREATE TRIGGER capture_business_change AFTER INSERT OR UPDATE OR DELETE ON %1$I.service_pass_types
      FOR EACH ROW EXECUTE FUNCTION %1$I.ritmica_capture_change('service_pass_type','service_id')
    """,
    """
    ALTER TABLE %1$I.dashboard_layouts
      ADD metric_cards jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(metric_cards)='array' AND
        NOT jsonb_path_exists(metric_cards, '$[*] ? (!exists(@.metric_id) || @.metric_id.type() != "string" || @.metric_id == "" || !exists(@.formula_version) || @.formula_version.type() != "number" || @.formula_version < 1)')),
      ADD presets jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(presets)='array'),
      ADD goals jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(goals)='object')
    """
  ]

  defp expand_master_pro_catalog do
    Enum.each(@definitions, &execute(String.replace(&1, "%1$I", "public")))

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(coalesce($1,current_user))", [
        System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
      ])

    execute("GRANT SELECT,INSERT,UPDATE,DELETE ON public.service_pass_types TO #{role}")
    ddl = Enum.map_join(@definitions, "\n", &"EXECUTE format($ddl$#{&1}$ddl$, studio);")

    execute("""
    CREATE FUNCTION platform.apply_studio_v5(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; grantee_name text;
    BEGIN
      #{ddl}
      FOR grantee_name IN SELECT grantee FROM information_schema.role_table_grants
        WHERE table_schema=studio AND table_name='services' AND privilege_type='INSERT'
      LOOP
        EXECUTE format('GRANT SELECT,INSERT,UPDATE,DELETE ON %I.service_pass_types TO %I', studio, grantee_name);
      END LOOP;
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (5,timezone(''UTC'',now()))',studio);
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v5(bigint) FROM PUBLIC")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version=1 THEN
        PERFORM platform.apply_studio_v2(NEW.organization_id);
        PERFORM platform.apply_studio_v3(NEW.organization_id);
        PERFORM platform.apply_studio_v4(NEW.organization_id);
        PERFORM platform.apply_studio_v5(NEW.organization_id);
        NEW.schema_version := 5;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END
    $$
    """)
  end

  defp owner_setup do
    alter table(:organization_profiles, prefix: "public") do
      add :setup_owner_id, references(:accounts, prefix: "public")
      add :setup_step, :text
      add :setup_revision, :integer, null: false, default: 1
      add :setup_fingerprint, :binary
    end
  end

  defp business_setup do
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
end

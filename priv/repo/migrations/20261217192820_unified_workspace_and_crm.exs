defmodule Ritmica.Repo.Migrations.UnifiedWorkspaceAndCrm do
  use Ecto.Migration

  def up do
    unified_catalog()
    unified_loyalty()
    unified_customers()
    customer_contact_audit()
    audit_applied_values()
    index_audit_history()
    extend_entity_notes()
    studio_v22_customer_category_description()
    studio_v23_segment_snapshots()
    studio_v24_segment_description()
  end

  defp unified_catalog do
    patch = """
    EXECUTE format('ALTER TABLE %I.services ADD COLUMN unified boolean NOT NULL DEFAULT false', studio);
    EXECUTE format('ALTER TABLE %I.service_categories ADD COLUMN unified boolean NOT NULL DEFAULT false', studio);
    EXECUTE format($sql$
      SELECT EXISTS (
        SELECT FROM %1$I.services s
        LEFT JOIN %1$I.service_categories c ON c.id=s.category_id
        WHERE s.owner_branch_id IS NULL AND (
          c.owner_branch_id IS NOT NULL OR s.price_max_minor IS NOT NULL OR
          EXISTS (SELECT FROM %1$I.offerings o WHERE o.service_id=s.id
            GROUP BY o.service_id HAVING count(DISTINCT o.price_minor)>1 OR
              bool_or(o.currency <> 'RUB' OR coalesce(o.duration_minutes,s.duration_minutes) <> s.duration_minutes
                OR (s.price_min_minor <> 0 AND o.price_minor <> s.price_min_minor))) OR
          EXISTS (SELECT FROM %1$I.service_branches a WHERE a.service_id=s.id AND a.active
            AND cardinality(c.branch_ids)>0 AND NOT a.branch_id=ANY(c.branch_ids))
        )
      )
    $sql$,studio) INTO blocked;
    IF NOT blocked THEN
      EXECUTE format($sql$
        UPDATE %1$I.service_categories SET unified=true WHERE owner_branch_id IS NULL;
        INSERT INTO %1$I.branch_category_settings(organization_id,category_id,branch_id,visible)
          SELECT c.organization_id,c.id,b.id,false FROM %1$I.service_categories c
          JOIN %1$I.branches b USING(organization_id)
          WHERE c.unified AND cardinality(c.branch_ids)>0 AND NOT b.id=ANY(c.branch_ids)
          ON CONFLICT (organization_id,branch_id,category_id) DO UPDATE SET visible=false;
        UPDATE %1$I.services s SET unified=true, price_min_minor=coalesce(
          (SELECT DISTINCT o.price_minor FROM %1$I.offerings o WHERE o.service_id=s.id),s.price_min_minor)
          WHERE owner_branch_id IS NULL;
        INSERT INTO %1$I.service_branches(organization_id,service_id,branch_id,active,visible)
          SELECT s.organization_id,s.id,b.id,true,false FROM %1$I.services s
          JOIN %1$I.branches b USING(organization_id) WHERE s.unified
          ON CONFLICT (organization_id,service_id,branch_id) DO NOTHING;
        UPDATE %1$I.service_branches a SET active=true,visible=false FROM %1$I.services s
          WHERE a.service_id=s.id AND s.unified AND NOT a.active;
      $sql$,studio);
    END IF;
    """

    execute("""
    DO $$
    DECLARE studio text := 'public'; blocked boolean;
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v16(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; blocked boolean;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (16,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v16(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..16, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 16;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  defp unified_loyalty do
    patch = """
    FOREACH tab IN ARRAY ARRAY['promotions','benefit_types'] LOOP
      EXECUTE format('ALTER TABLE %I.%I ADD COLUMN disabled_branch_ids bigint[]',studio,tab);
      EXECUTE format($sql$
        UPDATE %1$I.%2$I t SET disabled_branch_ids = ARRAY(
          SELECT b.id FROM %1$I.branches b WHERE b.organization_id=t.organization_id
            AND cardinality(t.branch_ids)>0 AND NOT b.id=ANY(t.branch_ids) ORDER BY b.id
        ) WHERE t.owner_branch_id IS NULL
          AND NOT EXISTS (SELECT FROM unnest(t.branch_ids) AS old(id)
            WHERE NOT EXISTS (SELECT FROM %1$I.branches b WHERE b.id=old.id AND b.organization_id=t.organization_id))
      $sql$,studio,tab);
    END LOOP;
    """

    execute("""
    DO $$
    DECLARE studio text := 'public'; tab text;
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v17(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; tab text;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (17,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v17(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..17, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 17;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  defp unified_customers do
    execute("""
    CREATE FUNCTION platform.customer_identity() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
    BEGIN
      IF TG_OP='INSERT' THEN
        NEW.person_id := coalesce(NEW.person_id, NEW.id);
      ELSIF NEW.person_id <> OLD.person_id OR NEW.branch_id <> OLD.branch_id THEN
        RAISE EXCEPTION 'immutable customer link';
      END IF;
      RETURN NEW;
    END $$;
    """)

    execute("""
    CREATE FUNCTION platform.customer_contacts() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
    BEGIN
      EXECUTE format('UPDATE %I.customers SET name=$1,phone=$2,phone_source=$3,contact_email=$4,updated_at=$5
        WHERE organization_id=$6 AND person_id=$7 AND id<>$8
        AND (name,phone,phone_source,contact_email) IS DISTINCT FROM ($1,$2,$3,$4)',TG_TABLE_SCHEMA)
        USING NEW.name,NEW.phone,NEW.phone_source,NEW.contact_email,NEW.updated_at,NEW.organization_id,NEW.person_id,NEW.id;
      RETURN NULL;
    END $$;
    """)

    patch = """
    EXECUTE format($sql$
      ALTER TABLE %1$I.customers ADD COLUMN person_id bigint, ALTER COLUMN phone DROP NOT NULL;
      UPDATE %1$I.customers SET person_id=id;
      ALTER TABLE %1$I.customers ALTER COLUMN person_id SET NOT NULL,
        ADD FOREIGN KEY (organization_id,person_id) REFERENCES %1$I.customers(organization_id,id),
        ADD UNIQUE (organization_id,person_id,branch_id);
      CREATE TRIGGER customer_identity BEFORE INSERT OR UPDATE ON %1$I.customers
        FOR EACH ROW EXECUTE FUNCTION platform.customer_identity();
      CREATE TRIGGER customer_contacts AFTER UPDATE OF name,phone,phone_source,contact_email ON %1$I.customers
        FOR EACH ROW WHEN (pg_trigger_depth()=0) EXECUTE FUNCTION platform.customer_contacts();
      INSERT INTO %1$I.customers(organization_id,branch_id,person_id,name,phone,phone_source,contact_email,inserted_at,updated_at)
        SELECT DISTINCT c.organization_id,b.branch_id,c.id,c.name,c.phone,c.phone_source,c.contact_email,c.inserted_at,c.updated_at
        FROM %1$I.bookings b JOIN %1$I.customers c ON c.id=b.customer_id AND c.organization_id=b.organization_id
        WHERE b.branch_id<>c.branch_id;
    $sql$,studio);
    """

    execute("""
    DO $$
    DECLARE studio text := 'public';
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v18(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (18,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v18(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..18, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 18;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  # The legacy trigger inserts into unqualified audit_events. Studio audit
  # functions have their own fixed search path and qualified destinations.
  defp customer_contact_audit,
    do:
      execute("ALTER FUNCTION platform.customer_contacts() SET search_path TO pg_catalog, public")

  defp audit_applied_values do
    # Retain change detection and the field allowlist. Existing events stay intact.
    patch = """
    SELECT pg_get_functiondef(format('%I.ritmica_capture_change()', studio)::regprocedure) INTO definition;
    IF position('''before'',before_row->k,''after'',after_row->k' IN definition) = 0 THEN
      RAISE EXCEPTION 'Unexpected audit value capture';
    END IF;
    EXECUTE replace(definition, '''before'',before_row->k,''after'',after_row->k', '''after'',after_row->k');
    """

    execute("""
    DO $$
    DECLARE studio text := 'public'; definition text;
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v19(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; definition text;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (19,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v19(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..19, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 19;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  defp index_audit_history do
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

  defp extend_entity_notes do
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

  defp studio_v22_customer_category_description do
    patch = """
    EXECUTE format('ALTER TABLE %I.customer_categories ADD COLUMN description text', studio);
    """

    execute("""
    DO $$
    DECLARE studio text := 'public';
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v22(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (22,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v22(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..22, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 22;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  defp studio_v23_segment_snapshots do
    patch = """
    EXECUTE format($ddl$
      ALTER TABLE %1$I.customer_segments ADD COLUMN enabled boolean NOT NULL DEFAULT true,
        ADD COLUMN calculated_at timestamp without time zone;
      CREATE TABLE %1$I.segment_members (
        organization_id bigint NOT NULL,
        segment_id bigint NOT NULL,
        customer_id bigint NOT NULL,
        PRIMARY KEY (organization_id,segment_id,customer_id),
        FOREIGN KEY (organization_id,segment_id) REFERENCES %1$I.customer_segments(organization_id,id) ON DELETE CASCADE,
        FOREIGN KEY (organization_id,customer_id) REFERENCES %1$I.customers(organization_id,id) ON DELETE CASCADE
      );
      CREATE INDEX segment_members_customer ON %1$I.segment_members(organization_id,customer_id);
    $ddl$,studio);
    FOR role_name IN SELECT grantee FROM information_schema.role_table_grants
      WHERE table_schema=studio AND table_name='customer_segments' AND privilege_type='INSERT' LOOP
      EXECUTE format('GRANT SELECT,INSERT,UPDATE,DELETE ON %I.segment_members TO %I',studio,role_name);
    END LOOP;
    """

    execute("""
    DO $$
    DECLARE studio text := 'public'; role_name text;
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v23(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id; role_name text;
    BEGIN
      #{patch}
      EXECUTE format('ALTER TABLE %I.segment_members ADD CONSTRAINT studio_owner CHECK (organization_id = %s)',studio,org_id);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (23,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v23(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..23, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 23;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end

  defp studio_v24_segment_description do
    patch = """
    EXECUTE format('ALTER TABLE %I.customer_segments ADD COLUMN description text', studio);
    """

    execute("""
    DO $$
    DECLARE studio text := 'public';
    BEGIN
      #{patch}
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v24(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE studio text := 'org_' || org_id;
    BEGIN
      #{patch}
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (24,timezone(''UTC'',now()))', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v24(bigint) FROM PUBLIC")

    upgrades =
      Enum.map_join(2..24, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")

    execute("""
    CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        #{upgrades}
        NEW.schema_version := 24;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END $$
    """)
  end
end

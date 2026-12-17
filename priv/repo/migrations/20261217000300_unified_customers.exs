defmodule Ritmica.Repo.Migrations.UnifiedCustomers do
  use Ecto.Migration

  def up do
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

  def down,
    do: raise(Ecto.MigrationError, message: "retain customer identities")
end

defmodule Ritmica.Repo.Migrations.AvailabilityStorage do
  use Ecto.Migration

  # Keep the route at v25. Earlier applications reject unknown route versions.
  def up do
    execute("""
    CREATE FUNCTION platform.install_availability_storage(studio text, org_id bigint)
    RETURNS void LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE role_name text;
    BEGIN
      IF to_regclass(format('%I.availability_scopes', studio)) IS NOT NULL THEN
        RETURN;
      END IF;

      EXECUTE format('ALTER TABLE %1$I.availability_days
        ADD COLUMN generation uuid,
        ADD COLUMN built_generation uuid,
        ADD COLUMN built_revision bigint,
        ADD COLUMN format_version integer,
        ADD COLUMN company_generation uuid,
        ADD COLUMN branch_generation uuid,
        ADD COLUMN rule_generation uuid,
        ADD COLUMN company_revision bigint,
        ADD COLUMN branch_revision bigint,
        ADD COLUMN rule_revision bigint,
        ADD COLUMN working jsonb[],
        ADD COLUMN breaks jsonb[],
        ADD COLUMN free jsonb[],
        ADD COLUMN built_at timestamptz,
        ADD COLUMN pending_since timestamptz,
        ADD COLUMN claim uuid,
        ADD COLUMN claim_until timestamptz,
        ADD CONSTRAINT availability_build CHECK (
          num_nonnulls(built_generation, built_revision, format_version, company_revision,
            branch_revision, rule_revision, company_generation, branch_generation, rule_generation,
            working, breaks, free, built_at) IN (0,13)
          AND built_revision > 0 AND format_version > 0
          AND company_revision > 0 AND branch_revision > 0 AND rule_revision > 0
          AND (built_generation IS NULL OR generation IS NOT NULL)),
        ADD CONSTRAINT availability_claim CHECK ((claim IS NULL) = (claim_until IS NULL)
          AND (claim IS NULL OR pending_since IS NOT NULL))', studio);
      -- SET DEFAULT separately to avoid rewriting existing days with a volatile expression.
      EXECUTE format('ALTER TABLE %I.availability_days ALTER generation SET DEFAULT gen_random_uuid()', studio);
      EXECUTE format('CREATE INDEX availability_pending ON %I.availability_days
        (organization_id, pending_since, id) WHERE pending_since IS NOT NULL', studio);

      EXECUTE format('CREATE TABLE %1$I.availability_scopes (
        id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
        organization_id bigint NOT NULL REFERENCES public.organizations(id),
        branch_id bigint,
        performer_id bigint,
        revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
        generation uuid NOT NULL DEFAULT gen_random_uuid(),
        first_day date, last_day date, next_day date, pending_since timestamptz,
        claim uuid, claim_until timestamptz,
        UNIQUE NULLS NOT DISTINCT (organization_id, branch_id, performer_id),
        FOREIGN KEY (organization_id, branch_id) REFERENCES %1$I.branches(organization_id,id),
        FOREIGN KEY (performer_id, organization_id, branch_id)
          REFERENCES %1$I.performer_branches(performer_id,organization_id,branch_id),
        CHECK (performer_id IS NULL OR branch_id IS NOT NULL),
        CHECK (num_nonnulls(first_day,last_day,next_day,pending_since) IN (0,4)
          AND next_day BETWEEN first_day AND last_day AND isfinite(first_day) AND isfinite(last_day)),
        CHECK ((claim IS NULL) = (claim_until IS NULL)
          AND (claim IS NULL OR pending_since IS NOT NULL))
      )', studio);
      EXECUTE format('CREATE INDEX availability_scope_pending ON %I.availability_scopes
        (organization_id, pending_since, id) WHERE pending_since IS NOT NULL', studio);
      IF org_id IS NOT NULL THEN
        EXECUTE format('ALTER TABLE %I.availability_scopes ADD CONSTRAINT studio_owner
          CHECK (organization_id = %s)', studio, org_id);
      END IF;
      FOR role_name IN SELECT grantee FROM information_schema.role_table_grants
        WHERE table_schema = studio AND table_name = 'availability_days' AND privilege_type = 'INSERT'
      LOOP
        EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON %I.availability_scopes TO %I', studio, role_name);
      END LOOP;
    END $$
    """)

    execute(
      "REVOKE ALL ON FUNCTION platform.install_availability_storage(text,bigint) FROM PUBLIC"
    )

    execute("SELECT platform.install_availability_storage('public', NULL)")

    # Both provision and OrganizationMigrator.synchronize hold the route exclusively.
    execute("""
    CREATE FUNCTION platform.ensure_availability_storage() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      PERFORM platform.install_availability_storage('org_' || NEW.organization_id, NEW.organization_id);
      RETURN NEW;
    END $$
    """)

    execute("""
    CREATE TRIGGER ensure_availability_storage AFTER UPDATE OF schema_version, source
    ON platform.organization_routes FOR EACH ROW WHEN (NEW.schema_version >= 25)
    EXECUTE FUNCTION platform.ensure_availability_storage()
    """)
  end

  def down, do: raise(Ecto.MigrationError, message: "roll forward or restore from backup")
end

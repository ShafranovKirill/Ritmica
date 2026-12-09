defmodule Ritmica.Repo.Migrations.RouteSharedOrganizationAudit do
  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION platform.route_shared_organization_audit() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    DECLARE
      route platform.organization_routes;
    BEGIN
      SELECT * INTO route FROM platform.organization_routes
        WHERE organization_id = NEW.organization_id FOR SHARE;
      IF route.source IS DISTINCT FROM 'studio' THEN
        RETURN NEW;
      END IF;
      IF route.state = 'paused' THEN
        RAISE EXCEPTION 'organization audit writes are paused' USING ERRCODE = '55000';
      END IF;

      EXECUTE format('INSERT INTO %I.audit_events
        (organization_id, actor_id, action, subject_id, inserted_at, branch_id, operation,
         subject_key, subject_type, initiator, changes, capture_transaction)
        SELECT ($1).organization_id, ($1).actor_id, ($1).action, ($1).subject_id,
         ($1).inserted_at, ($1).branch_id, ($1).operation, ($1).subject_key,
         ($1).subject_type, ($1).initiator, ($1).changes, ($1).capture_transaction',
        'org_' || NEW.organization_id) USING NEW;
      RETURN NULL;
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.route_shared_organization_audit() FROM PUBLIC")

    # Fire before guard_legacy_route. Only capture triggers (which do not
    # consume a RETURNING id) use this path.
    execute("""
    CREATE TRIGGER capture_shared_organization_audit BEFORE INSERT ON public.audit_events
    FOR EACH ROW WHEN (NEW.organization_id IS NOT NULL AND NEW.capture_transaction IS NOT NULL
      AND NEW.subject_type IN ('invitation', 'membership', 'onboarding_card',
        'onboarding_draft', 'organization', 'site_address'))
    EXECUTE FUNCTION platform.route_shared_organization_audit()
    """)
  end

  def down do
    execute("DROP TRIGGER capture_shared_organization_audit ON public.audit_events")
    execute("DROP FUNCTION platform.route_shared_organization_audit()")
  end
end

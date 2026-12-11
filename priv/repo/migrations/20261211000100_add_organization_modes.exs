defmodule Ritmica.Repo.Migrations.AddOrganizationModes do
  use Ecto.Migration

  def up do
    # NULL keeps an existing organization on its approved legacy rules.
    execute("ALTER TABLE public.organizations ADD mode text CHECK (mode IN ('master','pro'))")
    execute("ALTER TABLE public.organizations ALTER mode SET DEFAULT 'pro'")

    execute("""
    ALTER TABLE public.onboarding_drafts
      ADD mode text NOT NULL DEFAULT 'pro' CHECK (mode IN ('master','pro')),
      ADD scenario_version integer NOT NULL DEFAULT 1 CHECK (scenario_version > 0)
    """)

    execute("""
    CREATE TABLE public.organization_profiles (
      organization_id bigint PRIMARY KEY REFERENCES public.organizations(id) ON DELETE CASCADE,
      name text NOT NULL, country text, owner_kind text, director text,
      phone text, email text, tax_id text, logo_url text
    )
    """)

    execute("""
    INSERT INTO public.organization_profiles (organization_id, name)
      SELECT id, name FROM public.organizations
    """)

    execute("""
    CREATE FUNCTION platform.initialize_organization_profile() RETURNS trigger
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    BEGIN
      INSERT INTO public.organization_profiles (organization_id, name) VALUES (NEW.id, NEW.name);
      RETURN NEW;
    END
    $$
    """)

    execute("""
    CREATE TRIGGER initialize_profile AFTER INSERT ON public.organizations
      FOR EACH ROW EXECUTE FUNCTION platform.initialize_organization_profile()
    """)

    # Creation is part of the organization event. Profile edits use the usual
    # masked change capture, routed to the owner's active schema.
    execute("""
    CREATE TRIGGER capture_business_change AFTER UPDATE OR DELETE ON public.organization_profiles
      FOR EACH ROW EXECUTE FUNCTION public.ritmica_capture_change('organization_profile','organization_id')
    """)

    execute("""
    CREATE TRIGGER capture_profile_audit BEFORE INSERT ON public.audit_events
      FOR EACH ROW WHEN (NEW.subject_type='organization_profile' AND NEW.capture_transaction IS NOT NULL)
      EXECUTE FUNCTION platform.route_shared_organization_audit()
    """)

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(coalesce($1,current_user))", [
        System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
      ])

    execute("GRANT SELECT,INSERT,UPDATE ON public.organization_profiles TO #{role}")
  end

  def down,
    do:
      raise(Ecto.MigrationError, message: "retain profiles and modes during compatibility period")
end

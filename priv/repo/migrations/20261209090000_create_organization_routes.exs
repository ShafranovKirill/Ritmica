defmodule Ritmica.Repo.Migrations.CreateOrganizationRoutes do
  use Ecto.Migration

  def up do
    execute("CREATE SCHEMA platform")

    execute("""
    CREATE TABLE platform.organization_routes (
      organization_id bigint PRIMARY KEY REFERENCES public.organizations(id) ON DELETE CASCADE,
      source text NOT NULL DEFAULT 'legacy' CHECK (source IN ('legacy', 'studio')),
      state text NOT NULL DEFAULT 'active' CHECK (state IN ('active', 'paused')),
      generation bigint NOT NULL DEFAULT 0 CHECK (generation >= 0),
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

  def down do
    execute("DROP TRIGGER register_organization_route ON public.organizations")
    execute("DROP FUNCTION platform.register_organization_route()")
    execute("DROP TABLE platform.organization_routes")
    execute("DROP SCHEMA platform")
  end
end

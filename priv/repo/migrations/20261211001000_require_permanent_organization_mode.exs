defmodule Ritmica.Repo.Migrations.RequirePermanentOrganizationMode do
  use Ecto.Migration

  def up do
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

  def down do
    execute("DROP TRIGGER keep_organization_mode ON public.organizations")
    execute("DROP FUNCTION platform.keep_organization_mode()")
    execute("ALTER TABLE public.organizations ALTER COLUMN mode DROP NOT NULL")
  end
end

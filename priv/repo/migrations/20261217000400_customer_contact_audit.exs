defmodule Ritmica.Repo.Migrations.CustomerContactAudit do
  use Ecto.Migration

  # The legacy trigger inserts into unqualified audit_events. Studio audit
  # functions have their own fixed search path and qualified destinations.
  def up,
    do:
      execute("ALTER FUNCTION platform.customer_contacts() SET search_path TO pg_catalog, public")

  def down,
    do: execute("ALTER FUNCTION platform.customer_contacts() SET search_path TO pg_catalog")
end

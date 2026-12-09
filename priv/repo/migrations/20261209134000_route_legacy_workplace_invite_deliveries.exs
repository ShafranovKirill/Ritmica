defmodule Ritmica.Repo.Migrations.RouteLegacyWorkplaceInviteDeliveries do
  use Ecto.Migration

  def up do
    execute("SET LOCAL lock_timeout = '2s'")

    execute("""
    INSERT INTO platform.legacy_email_delivery_routes (delivery_id, organization_id)
    SELECT d.id, i.organization_id
    FROM public.notification_deliveries d
    JOIN public.invitations i ON d.system_key = i.id::text
    WHERE d.system_purpose = 'workplace_invite'
    ON CONFLICT (delivery_id) DO NOTHING
    """)

    execute("""
    DO $$
    BEGIN
      IF EXISTS (
        SELECT FROM public.notification_deliveries d
        JOIN public.invitations i ON d.system_key = i.id::text
        JOIN platform.legacy_email_delivery_routes r ON r.delivery_id = d.id
        WHERE d.system_purpose = 'workplace_invite'
          AND r.organization_id <> i.organization_id
      ) THEN
        RAISE EXCEPTION 'legacy workplace invitation mail ownership differs from its route';
      END IF;
    END
    $$
    """)
  end

  def down do
    raise Ecto.MigrationError, message: "retain the legacy workplace invitation mail routes"
  end
end

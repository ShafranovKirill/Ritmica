defmodule Ritmica.Repo.Migrations.RouteLegacyEmailDeliveries do
  use Ecto.Migration

  def up do
    execute("LOCK TABLE public.notification_deliveries IN SHARE ROW EXCLUSIVE MODE")

    execute("""
    CREATE TABLE platform.legacy_email_delivery_routes (
      delivery_id bigint PRIMARY KEY,
      organization_id bigint NOT NULL REFERENCES platform.organization_routes(organization_id)
        ON DELETE CASCADE
    )
    """)

    execute("""
    INSERT INTO platform.legacy_email_delivery_routes (delivery_id, organization_id)
    SELECT d.id, coalesce(r.organization_id, c.organization_id, i.organization_id, a.organization_id)
    FROM public.notification_deliveries d
    LEFT JOIN public.notification_rules r ON r.id = d.rule_id
    LEFT JOIN public.email_challenges c ON d.system_purpose = 'challenge' AND d.system_key = c.id::text
    LEFT JOIN public.invitations i ON d.system_purpose = 'staff_invitation' AND d.system_key = i.id::text
    LEFT JOIN (
      SELECT operation_id, min(organization_id) AS organization_id
      FROM public.email_audit_events
      WHERE purpose = 'email_change' AND outcome = 'completed'
      GROUP BY operation_id
      HAVING count(DISTINCT organization_id) = 1 AND bool_and(organization_id IS NOT NULL)
    ) a ON d.system_purpose = 'email_changed' AND d.system_key IN
      (a.operation_id::text || ':old', a.operation_id::text || ':new')
    WHERE coalesce(r.organization_id, c.organization_id, i.organization_id, a.organization_id) IS NOT NULL
    """)

    flush()
    runtime_role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [runtime_role])

    execute("GRANT SELECT, INSERT ON platform.legacy_email_delivery_routes TO #{role}")
  end

  def down, do: execute("DROP TABLE platform.legacy_email_delivery_routes")
end

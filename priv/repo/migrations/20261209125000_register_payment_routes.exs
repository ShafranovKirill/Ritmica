defmodule Ritmica.Repo.Migrations.RegisterPaymentRoutes do
  use Ecto.Migration

  def up do
    execute("""
    CREATE TABLE platform.payment_routes (
      reference uuid PRIMARY KEY,
      organization_id bigint NOT NULL REFERENCES platform.organization_routes(organization_id)
        ON DELETE CASCADE,
      attempt_id bigint NOT NULL,
      store_id bigint
    )
    """)

    execute("""
    INSERT INTO platform.payment_routes (reference, organization_id, attempt_id, store_id)
    SELECT reference, organization_id, id, store_id
      FROM public.payment_attempts
    ON CONFLICT (reference) DO NOTHING
    """)

    for {prefix, organization_id} <- existing_studio_schemas() do
      execute("""
      INSERT INTO platform.payment_routes (reference, organization_id, attempt_id, store_id)
      SELECT reference, organization_id, id, store_id
        FROM #{prefix}.payment_attempts
       WHERE organization_id = #{organization_id}
      ON CONFLICT (reference) DO NOTHING
      """)
    end

    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])
    execute("GRANT SELECT, INSERT ON platform.payment_routes TO #{role}")
  end

  def down do
    execute("DROP TABLE platform.payment_routes")
  end

  defp existing_studio_schemas do
    %{rows: rows} =
      repo().query!("""
      SELECT n.nspname, r.organization_id
      FROM platform.organization_routes r
      JOIN pg_namespace n ON n.nspname = 'org_' || r.organization_id
      JOIN pg_class c ON c.relnamespace = n.oid AND c.relname = 'payment_attempts'
      WHERE r.source = 'studio'
      ORDER BY r.organization_id
      """)

    rows
  end
end

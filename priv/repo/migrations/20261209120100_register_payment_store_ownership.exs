defmodule Ritmica.Repo.Migrations.RegisterPaymentStoreOwnership do
  use Ecto.Migration

  def up do
    execute("LOCK TABLE public.payment_stores IN SHARE ROW EXCLUSIVE MODE")

    execute("""
    CREATE TABLE platform.payment_store_routes (
      organization_id bigint NOT NULL REFERENCES platform.organization_routes(organization_id)
        ON DELETE CASCADE,
      store_id bigint NOT NULL,
      provider varchar(255) NOT NULL,
      account_ref varchar(255) NOT NULL,
      mode varchar(255) NOT NULL,
      webhook_token uuid NOT NULL UNIQUE,
      PRIMARY KEY (organization_id, store_id),
      UNIQUE (provider, account_ref, mode)
    )
    """)

    execute("""
    INSERT INTO platform.payment_store_routes
      (organization_id, store_id, provider, account_ref, mode, webhook_token)
    SELECT organization_id, id, provider, account_ref, mode, webhook_token
      FROM public.payment_stores
    """)

    flush()

    %{rows: rows} =
      repo().query!("""
      SELECT n.nspname, r.organization_id
      FROM platform.organization_routes r
      JOIN pg_namespace n ON n.nspname = 'org_' || r.organization_id
      WHERE r.source = 'studio'
      ORDER BY r.organization_id
      """)

    for [prefix, org] <- rows do
      execute("""
      INSERT INTO platform.payment_store_routes
        (organization_id, store_id, provider, account_ref, mode, webhook_token)
      SELECT s.organization_id, s.id, s.provider, s.account_ref, s.mode, s.webhook_token
        FROM #{prefix}.payment_stores s
       WHERE s.organization_id = #{org} AND NOT EXISTS (
         SELECT FROM platform.payment_store_routes r
          WHERE (r.organization_id, r.store_id, r.provider, r.account_ref, r.mode, r.webhook_token)
              = (s.organization_id, s.id, s.provider, s.account_ref, s.mode, s.webhook_token)
       )
      """)
    end

    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])
    execute("GRANT SELECT, INSERT ON platform.payment_store_routes TO #{role}")
  end

  def down do
    execute("DROP TABLE platform.payment_store_routes")
  end
end

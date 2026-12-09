defmodule Ritmica.Repo.Migrations.RouteClientAttempts do
  use Ecto.Migration

  def up do
    execute("LOCK TABLE public.client_attempts IN SHARE ROW EXCLUSIVE MODE")

    execute("""
    CREATE TABLE platform.client_attempt_routes (
      state varchar(255) PRIMARY KEY,
      provider varchar(255) NOT NULL,
      organization_id bigint NOT NULL REFERENCES platform.organization_routes(organization_id)
        ON DELETE CASCADE,
      attempt_id bigint NOT NULL,
      launch_hash bytea UNIQUE,
      phone_hash bytea,
      inserted_at timestamp(6) without time zone NOT NULL,
      expires_at timestamp(6) without time zone NOT NULL,
      UNIQUE (organization_id, attempt_id)
    )
    """)

    execute("""
    CREATE INDEX client_attempt_routes_phone_budget
    ON platform.client_attempt_routes (phone_hash, inserted_at) WHERE phone_hash IS NOT NULL
    """)

    execute("""
    INSERT INTO platform.client_attempt_routes
      (state, provider, organization_id, attempt_id, launch_hash, phone_hash, inserted_at, expires_at)
    SELECT a.state, a.provider, f.organization_id, a.id, a.launch_hash,
           CASE WHEN a.phone IS NOT NULL THEN sha256(convert_to(a.phone, 'UTF8')) END,
           a.inserted_at, a.expires_at
    FROM public.client_attempts a JOIN public.client_flows f ON f.id = a.flow_id
    WHERE a.expires_at > timezone('UTC', now()) OR
          a.inserted_at > timezone('UTC', now()) - INTERVAL '10 minutes'
    """)

    flush()
    runtime_role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [runtime_role])

    execute("GRANT SELECT, INSERT, UPDATE, DELETE ON platform.client_attempt_routes TO #{role}")
  end

  def down, do: execute("DROP TABLE platform.client_attempt_routes")
end

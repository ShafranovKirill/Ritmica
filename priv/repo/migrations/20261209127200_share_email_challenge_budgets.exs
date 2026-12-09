defmodule Ritmica.Repo.Migrations.ShareEmailChallengeBudgets do
  use Ecto.Migration

  def up do
    execute("LOCK TABLE public.email_challenges IN SHARE ROW EXCLUSIVE MODE")

    execute("""
    CREATE TABLE platform.email_challenge_budget (
      id uuid PRIMARY KEY,
      address_key bytea NOT NULL,
      ip_key bytea NOT NULL,
      inserted_at timestamp(6) without time zone NOT NULL
    )
    """)

    execute(
      "CREATE INDEX email_challenge_budget_address ON platform.email_challenge_budget (address_key, inserted_at)"
    )

    execute(
      "CREATE INDEX email_challenge_budget_ip ON platform.email_challenge_budget (ip_key, inserted_at)"
    )

    execute("""
    INSERT INTO platform.email_challenge_budget (id, address_key, ip_key, inserted_at)
    SELECT id, address_key, ip_key, inserted_at FROM public.email_challenges
    WHERE inserted_at > timezone('UTC', now()) - INTERVAL '10 minutes'
    """)

    flush()
    runtime_role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [runtime_role])

    execute("GRANT SELECT, INSERT, DELETE ON platform.email_challenge_budget TO #{role}")
  end

  def down, do: execute("DROP TABLE platform.email_challenge_budget")
end

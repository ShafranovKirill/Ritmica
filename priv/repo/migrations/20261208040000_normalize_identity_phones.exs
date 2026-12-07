defmodule Ritmica.Repo.Migrations.NormalizeIdentityPhones do
  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION pg_temp.identity_phone(value text) RETURNS text
    LANGUAGE sql IMMUTABLE STRICT AS $$
      SELECT CASE
        WHEN n ~ '^[78][0-9]{10}$' THEN '+7' || right(n, 10)
        WHEN n ~ '^[0-9]{10}$' THEN '+7' || n
        WHEN n ~ '^[+]7[0-9]{10}$' OR n ~ '^[+][1-689][0-9]{7,14}$' THEN n
      END
      FROM (SELECT regexp_replace(value, '[[:space:]().-]', '', 'g') AS n) AS stripped
    $$
    """)

    # These are contact data, not account keys. Matching phone numbers never merge rows.
    for table <- ~w(customers client_flows client_attempts) do
      execute("""
      UPDATE #{table} SET phone = pg_temp.identity_phone(phone)
      WHERE phone <> pg_temp.identity_phone(phone)
      """)
    end

    # Prevent a new or edited credential from invalidating the uniqueness check mid-update.
    execute("LOCK TABLE workplace_credentials, client_credentials IN SHARE ROW EXCLUSIVE MODE")

    execute("""
    WITH candidates AS (
      SELECT account_id, pg_temp.identity_phone(verified_recovery_phone) AS phone,
             count(*) OVER (PARTITION BY pg_temp.identity_phone(verified_recovery_phone)) AS matches
      FROM workplace_credentials WHERE verified_recovery_phone IS NOT NULL
    )
    UPDATE workplace_credentials AS w SET verified_recovery_phone = c.phone
    FROM candidates AS c WHERE c.matches = 1 AND c.account_id = w.account_id
      AND c.phone <> w.verified_recovery_phone
    """)

    execute("""
    WITH candidates AS (
      SELECT id, pg_temp.identity_phone(subject) AS phone,
             count(*) OVER (PARTITION BY organization_id, pg_temp.identity_phone(subject)) AS matches
      FROM client_credentials WHERE provider = 'phone'
    )
    UPDATE client_credentials AS k SET subject = c.phone
    FROM candidates AS c WHERE c.matches = 1 AND c.id = k.id AND c.phone <> k.subject
    """)

    execute("DROP FUNCTION pg_temp.identity_phone(text)")
  end

  def down, do: :ok
end

defmodule Ritmica.Repo.Migrations.NormalizeContactPhones do
  use Ecto.Migration

  def up do
    # Keep unrecognizable legacy values available for correction by their owner.
    execute("""
    CREATE FUNCTION pg_temp.canonical_contact_phone(value text) RETURNS text
    LANGUAGE sql IMMUTABLE STRICT AS $$
      SELECT CASE
        WHEN n ~ '^[78][0-9]{10}$' THEN '+7' || right(n, 10)
        WHEN n ~ '^[0-9]{10}$' THEN '+7' || n
        WHEN n ~ '^[+]7[0-9]{10}$' OR n ~ '^[+][1-689][0-9]{7,14}$' THEN n
        ELSE value END
      FROM (SELECT regexp_replace(value, '[[:space:]().-]', '', 'g') AS n) AS stripped
    $$
    """)

    for table <- ~w(staff_personnel onboarding_cards) do
      execute("""
      UPDATE #{table} SET phone = pg_temp.canonical_contact_phone(phone)
      WHERE phone <> pg_temp.canonical_contact_phone(phone)
      """)
    end

    for {table, column, path} <- [
          {"onboarding_drafts", "data", "{phone}"},
          {"publications", "draft", "{theme,phone}"}
        ] do
      execute("""
      UPDATE #{table}
      SET #{column} = jsonb_set(#{column}, '#{path}', to_jsonb(pg_temp.canonical_contact_phone(#{column} #>> '#{path}')))
      WHERE jsonb_typeof(#{column} #> '#{path}') = 'string'
        AND #{column} #>> '#{path}' <> pg_temp.canonical_contact_phone(#{column} #>> '#{path}')
      """)
    end

    execute("DROP FUNCTION pg_temp.canonical_contact_phone(text)")
  end

  # Formatting is not recoverable. Canonical numbers are compatible with earlier code.
  def down, do: :ok
end

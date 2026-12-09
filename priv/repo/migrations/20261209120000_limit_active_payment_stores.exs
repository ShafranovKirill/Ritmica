defmodule Ritmica.Repo.Migrations.LimitActivePaymentStores do
  use Ecto.Migration

  def up do
    prefixes = ["public" | existing_studio_schemas()]
    Enum.each(prefixes, &verify_active_choice!/1)
    Enum.each(prefixes, &install_index/1)

    execute("""
    CREATE FUNCTION platform.enforce_one_active_payment_store() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      EXECUTE format('CREATE UNIQUE INDEX IF NOT EXISTS payment_stores_one_active
        ON %I.payment_stores (organization_id) WHERE active', 'org_' || NEW.organization_id);
      RETURN NEW;
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.enforce_one_active_payment_store() FROM PUBLIC")

    execute("""
    CREATE TRIGGER enforce_one_active_payment_store
    AFTER UPDATE OF source ON platform.organization_routes
    FOR EACH ROW WHEN (OLD.source IS DISTINCT FROM NEW.source AND NEW.source = 'studio')
    EXECUTE FUNCTION platform.enforce_one_active_payment_store()
    """)
  end

  def down do
    execute("DROP TRIGGER enforce_one_active_payment_store ON platform.organization_routes")
    execute("DROP FUNCTION platform.enforce_one_active_payment_store()")

    for prefix <- ["public" | existing_studio_schemas()] do
      execute("DROP INDEX IF EXISTS #{prefix}.payment_stores_one_active")
    end
  end

  defp install_index(prefix) do
    execute("""
    CREATE UNIQUE INDEX IF NOT EXISTS payment_stores_one_active
    ON #{prefix}.payment_stores (organization_id) WHERE active
    """)
  end

  defp verify_active_choice!(prefix) do
    %{rows: rows} =
      repo().query!("""
      SELECT organization_id
      FROM #{prefix}.payment_stores
      WHERE active
      GROUP BY organization_id
      HAVING count(*) > 1
      ORDER BY organization_id
      """)

    if rows != [] do
      ids = rows |> List.flatten() |> Enum.join(", ")

      raise "Multiple active payment stores in #{prefix} for organizations #{ids}. " <>
              "Select the active store before applying this migration."
    end
  end

  defp existing_studio_schemas do
    %{rows: rows} =
      repo().query!("""
      SELECT n.nspname
      FROM platform.organization_routes r
      JOIN pg_namespace n ON n.nspname = 'org_' || r.organization_id
      JOIN pg_class c ON c.relnamespace = n.oid AND c.relname = 'payment_stores'
      ORDER BY r.organization_id
      """)

    List.flatten(rows)
  end
end

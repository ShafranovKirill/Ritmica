defmodule Ritmica.Repo.Migrations.RecordStudioMigrationFailures do
  use Ecto.Migration

  def up do
    execute("""
    CREATE TABLE platform.organization_migration_failures (
      organization_id bigint PRIMARY KEY
        REFERENCES platform.organization_routes(organization_id) ON DELETE CASCADE,
      reason text NOT NULL,
      checked_at timestamptz NOT NULL DEFAULT clock_timestamp()
    )
    """)

    # A failed route lock must still be reportable while that route is in use.
    execute("ALTER TABLE platform.organization_routes DROP COLUMN migration_error")
  end

  def down do
    execute("ALTER TABLE platform.organization_routes ADD COLUMN migration_error text")
    execute("DROP TABLE platform.organization_migration_failures")
  end
end

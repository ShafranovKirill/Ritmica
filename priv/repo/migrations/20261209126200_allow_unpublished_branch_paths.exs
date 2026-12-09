defmodule Ritmica.Repo.Migrations.AllowUnpublishedBranchPaths do
  use Ecto.Migration

  def up do
    execute(
      "ALTER TABLE platform.organization_branch_paths ALTER COLUMN first_published_at DROP NOT NULL"
    )
  end

  def down do
    execute("""
    UPDATE platform.organization_branch_paths
    SET first_published_at = COALESCE(first_published_at, now())
    WHERE first_published_at IS NULL
    """)

    execute(
      "ALTER TABLE platform.organization_branch_paths ALTER COLUMN first_published_at SET NOT NULL"
    )
  end
end

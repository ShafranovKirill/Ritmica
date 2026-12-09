defmodule Ritmica.Repo.Migrations.CreateOrganizationBranchPaths do
  use Ecto.Migration

  def up do
    execute("""
    CREATE TABLE platform.organization_branch_paths (
      organization_id bigint NOT NULL
        REFERENCES platform.organization_routes(organization_id) ON DELETE CASCADE,
      branch_id bigint NOT NULL CHECK (branch_id > 0),
      path varchar(63) NOT NULL
        CHECK (path ~ '^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$'),
      first_published_at timestamptz,
      currently_published boolean NOT NULL DEFAULT true,
      PRIMARY KEY (organization_id, branch_id),
      UNIQUE (organization_id, path)
    )
    """)

    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])
    execute("GRANT SELECT, INSERT, UPDATE ON platform.organization_branch_paths TO #{role}")
  end

  def down do
    execute("DROP TABLE platform.organization_branch_paths")
  end
end

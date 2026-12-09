defmodule Ritmica.Repo.Migrations.AllowUnpublishedBranchPathCleanup do
  use Ecto.Migration

  def up do
    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])
    execute("GRANT DELETE ON platform.organization_branch_paths TO #{role}")
  end

  def down do
    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])
    execute("REVOKE DELETE ON platform.organization_branch_paths FROM #{role}")
  end
end

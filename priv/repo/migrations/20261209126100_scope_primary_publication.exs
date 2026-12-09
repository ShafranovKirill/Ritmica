defmodule Ritmica.Repo.Migrations.ScopePrimaryPublication do
  use Ecto.Migration

  def up do
    alter table("organization_routes", prefix: "platform") do
      add :primary_form_id, :bigint
    end

    create constraint("organization_routes", :organization_routes_primary_form_id_positive,
             prefix: "platform",
             check: "primary_form_id IS NULL OR primary_form_id > 0"
           )

    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])
    execute("GRANT UPDATE (primary_form_id) ON platform.organization_routes TO #{role}")
  end

  def down do
    drop constraint("organization_routes", :organization_routes_primary_form_id_positive,
           prefix: "platform"
         )

    alter table("organization_routes", prefix: "platform") do
      remove :primary_form_id
    end
  end
end

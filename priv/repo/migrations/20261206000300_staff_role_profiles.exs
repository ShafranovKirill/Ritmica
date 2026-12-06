defmodule Ritmica.Repo.Migrations.StaffRoleProfiles do
  use Ecto.Migration

  def change do
    for table_name <- [:memberships, :invitations] do
      alter table(table_name) do
        add :role_profile, :string
      end

      create constraint(table_name, :valid_role_profile,
               check: "role_profile IS NULL OR (role = 'admin' AND role_profile = 'reception')"
             )
    end
  end
end

defmodule Ritmica.Repo.Migrations.AddRolePolicies do
  use Ecto.Migration

  def change do
    alter table(:organizations) do
      add :role_policies, :map, null: false, default: %{}
    end

    for source <- [:memberships, :invitations] do
      alter table(source) do
        add :all_branches, :boolean, null: false, default: false
      end
    end
  end
end

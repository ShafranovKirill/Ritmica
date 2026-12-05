defmodule Ritmica.Repo.Migrations.AddInitialStaffPassword do
  use Ecto.Migration

  def change do
    alter table(:workplace_credentials) do
      add :offer_password_change, :boolean, null: false, default: false
      add :provisioning_org_id, references(:organizations)
    end
  end
end

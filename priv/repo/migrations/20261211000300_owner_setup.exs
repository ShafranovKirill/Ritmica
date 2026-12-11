defmodule Ritmica.Repo.Migrations.OwnerSetup do
  use Ecto.Migration

  def change do
    alter table(:organization_profiles, prefix: "public") do
      add :setup_owner_id, references(:accounts, prefix: "public")
      add :setup_step, :text
      add :setup_revision, :integer, null: false, default: 1
      add :setup_fingerprint, :binary
    end
  end
end

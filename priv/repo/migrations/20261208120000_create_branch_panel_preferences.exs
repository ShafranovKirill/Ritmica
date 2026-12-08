defmodule Ritmica.Repo.Migrations.CreateBranchPanelPreferences do
  use Ecto.Migration

  def change do
    create table(:branch_panel_preferences, primary_key: false) do
      add :account_id, references(:accounts, on_delete: :delete_all), primary_key: true
      add :branch_id, references(:branches, on_delete: :delete_all), primary_key: true
      add :enabled, :boolean, null: false, default: false
      add :favorites, {:array, :string}, null: false
    end

    create index(:branch_panel_preferences, [:branch_id])
  end
end

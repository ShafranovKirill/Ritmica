defmodule Ritmica.Repo.Migrations.CreateDashboardLayouts do
  use Ecto.Migration

  def change do
    create table(:dashboard_layouts, primary_key: false) do
      add :account_id, references(:accounts, on_delete: :delete_all), primary_key: true
      add :organization_id, references(:organizations, on_delete: :delete_all), primary_key: true
      add :widgets, {:array, :string}, null: false
      add :shortcuts, {:array, :string}, null: false
    end

    create index(:dashboard_layouts, [:organization_id])
  end
end

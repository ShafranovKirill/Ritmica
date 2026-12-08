defmodule Ritmica.Repo.Migrations.CreateBranchOverviewLayouts do
  use Ecto.Migration

  def change do
    create table(:branch_overview_layouts, primary_key: false) do
      add :account_id, references(:accounts, on_delete: :delete_all), primary_key: true
      add :organization_id, references(:organizations, on_delete: :delete_all), primary_key: true

      add :branch_id,
          references(:branches,
            with: [organization_id: :organization_id],
            on_delete: :delete_all
          ),
          primary_key: true

      add :widgets, {:array, :string}, null: false
    end

    create index(:branch_overview_layouts, [:organization_id, :branch_id])
  end
end

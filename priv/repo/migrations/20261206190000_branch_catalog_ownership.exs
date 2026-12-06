defmodule Ritmica.Repo.Migrations.BranchCatalogOwnership do
  use Ecto.Migration

  def change do
    for table <- [:services, :service_categories, :benefit_types] do
      alter table(table) do
        add :owner_branch_id, references(:branches, with: [organization_id: :organization_id])
      end
    end

    for table <- [:service_categories, :benefit_types] do
      alter table(table) do
        add :branch_ids, {:array, :bigint}, null: false, default: []
      end
    end

    alter table(:visit_passes) do
      add :branch_ids, {:array, :bigint}
    end

    drop unique_index(:service_categories, [:organization_id, :name])

    create unique_index(:service_categories, [:organization_id, :name],
             where: "owner_branch_id IS NULL"
           )

    create unique_index(:service_categories, [:owner_branch_id, :name])
  end
end

defmodule Ritmica.Repo.Migrations.AddBranchCatalogSettings do
  use Ecto.Migration

  def change do
    alter table(:service_branches) do
      add :visible, :boolean, null: false, default: true
    end

    create table(:branch_category_settings, primary_key: false) do
      add :organization_id, references(:organizations), primary_key: true

      add :branch_id,
          references(:branches,
            with: [organization_id: :organization_id],
            on_delete: :delete_all
          ),
          primary_key: true

      add :category_id,
          references(:service_categories,
            with: [organization_id: :organization_id],
            on_delete: :delete_all
          ),
          primary_key: true

      add :position, :integer
      add :visible, :boolean, null: false, default: true
    end

    for table <- ~w(branch_category_settings service_branches) do
      execute(
        "CREATE TRIGGER public_catalog_revision AFTER INSERT OR UPDATE OR DELETE ON #{table} FOR EACH ROW EXECUTE FUNCTION bump_public_catalog_revision()",
        "DROP TRIGGER public_catalog_revision ON #{table}"
      )
    end
  end
end

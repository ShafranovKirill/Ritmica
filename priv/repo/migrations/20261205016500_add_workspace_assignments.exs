defmodule Ritmica.Repo.Migrations.AddWorkspaceAssignments do
  use Ecto.Migration

  def up do
    alter table(:performer_branches) do
      add :active, :boolean, null: false, default: true
    end

    create table(:service_branches, primary_key: false) do
      add :organization_id, references(:organizations), primary_key: true

      add :service_id, references(:services, with: [organization_id: :organization_id]),
        primary_key: true

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        primary_key: true

      add :active, :boolean, null: false, default: true
    end

    create index(:service_branches, [:organization_id, :branch_id, :service_id])

    execute """
    INSERT INTO service_branches (organization_id, service_id, branch_id)
    SELECT DISTINCT organization_id, service_id, branch_id FROM offerings
    ON CONFLICT DO NOTHING
    """

    alter table(:audit_events) do
      add :branch_id, references(:branches, with: [organization_id: :organization_id])
    end
  end

  def down do
    alter table(:audit_events) do
      remove :branch_id
    end

    drop table(:service_branches)

    alter table(:performer_branches) do
      remove :active
    end
  end
end

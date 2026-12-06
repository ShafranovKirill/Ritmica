defmodule Ritmica.Repo.Migrations.CreatePromotions do
  use Ecto.Migration

  def change do
    create table(:promotions) do
      add :organization_id, references(:organizations), null: false
      add :owner_branch_id, references(:branches, with: [organization_id: :organization_id])
      add :branch_ids, {:array, :bigint}, null: false, default: []
      add :name, :text, null: false
      add :percent, :integer, null: false
      add :active, :boolean, null: false, default: true
      timestamps(type: :utc_datetime_usec)
    end

    create index(:promotions, [:organization_id, :active])
  end
end

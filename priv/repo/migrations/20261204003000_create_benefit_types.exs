defmodule Ritmica.Repo.Migrations.CreateBenefitTypes do
  use Ecto.Migration

  def change do
    create table(:benefit_types) do
      add :organization_id, references(:organizations), null: false
      add :kind, :text, null: false
      add :name, :text, null: false
      add :price_minor, :bigint
      add :nominal_minor, :bigint
      add :currency, :text, null: false
      add :terms, :map, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create index(:benefit_types, [:organization_id, :kind, :id])
  end
end

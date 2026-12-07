defmodule Ritmica.Repo.Migrations.AddBranchProfileFields do
  use Ecto.Migration

  def change do
    alter table(:branches) do
      add :phone, :string
      add :logo_data, :text
      add :description, :text
    end
  end
end

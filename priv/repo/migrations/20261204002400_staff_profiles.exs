defmodule Ritmica.Repo.Migrations.StaffProfiles do
  use Ecto.Migration

  def change do
    alter table(:performers) do
      add :position, :string
      add :specialization, :string
      add :photo_data, :text
      add :dismissed, :boolean, null: false, default: false
      add :archived, :boolean, null: false, default: false
    end
  end
end

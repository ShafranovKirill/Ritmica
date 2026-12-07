defmodule Ritmica.Repo.Migrations.AddBookingEditorFields do
  use Ecto.Migration

  def change do
    alter table(:bookings) do
      add :editor_fields, :map, null: false, default: %{}
    end

    create table(:booking_categories) do
      add :organization_id, references(:organizations, on_delete: :delete_all), null: false
      add :name, :string, null: false
    end

    create unique_index(:booking_categories, [:organization_id, :name])
  end
end

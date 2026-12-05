defmodule Ritmica.Repo.Migrations.CreateBookingMedia do
  use Ecto.Migration

  def change do
    create table(:booking_media, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :form_id, references(:publications, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      add :attached_at, :utc_datetime_usec
      add :band, :binary, null: false
      add :original, :binary, null: false
      add :small, :binary, null: false
      add :medium, :binary, null: false
      add :large, :binary, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:booking_media, [:form_id])
    create index(:booking_media, [:inserted_at])
  end
end

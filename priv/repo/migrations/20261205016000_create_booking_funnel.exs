defmodule Ritmica.Repo.Migrations.CreateBookingFunnel do
  use Ecto.Migration

  def change do
    create table(:booking_funnel_events, primary_key: false) do
      add :form_id, references(:publications, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :version_id, references(:publication_versions, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :journey, :uuid, null: false, primary_key: true
      add :step, :string, null: false, primary_key: true
      add :source, :string, null: false
      add :link_key, :string, null: false
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:booking_funnel_events, [:form_id, :inserted_at])
  end
end

defmodule Ritmica.Repo.Migrations.CreateBookingSeriesTemplates do
  use Ecto.Migration

  def change do
    create table(:booking_series_templates) do
      add :organization_id, references(:organizations), null: false

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        null: false

      add :name, :string, null: false, size: 100
      add :frequency, :string, null: false
      add :interval, :integer, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:booking_series_templates, [:branch_id, :name])

    create constraint(:booking_series_templates, :valid_series_pattern,
             check: "frequency IN ('day', 'week', 'month') AND interval BETWEEN 1 AND 365"
           )
  end
end

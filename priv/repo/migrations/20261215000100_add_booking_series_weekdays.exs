defmodule Ritmica.Repo.Migrations.AddBookingSeriesWeekdays do
  use Ecto.Migration

  def change do
    alter table(:booking_series_templates) do
      add :weekdays, {:array, :integer}, null: false, default: []
    end
  end
end

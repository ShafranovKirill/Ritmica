defmodule Ritmica.Repo.Migrations.CreateOnlineBookingHours do
  use Ecto.Migration

  def change do
    create table(:online_booking_hours) do
      add :branch_id, references(:branches, on_delete: :delete_all), null: false
      add :performer_id, references(:performers, on_delete: :delete_all), null: false
      add :day, :date, null: false
      add :minutes, {:array, :integer}, null: false
    end

    create unique_index(:online_booking_hours, [:branch_id, :performer_id, :day])
  end
end

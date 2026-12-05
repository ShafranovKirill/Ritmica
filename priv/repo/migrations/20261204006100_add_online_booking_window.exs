defmodule Ritmica.Repo.Migrations.AddOnlineBookingWindow do
  use Ecto.Migration

  def change do
    alter table(:online_booking_hours) do
      add :from_minute, :integer, null: false, default: 0
      add :to_minute, :integer, null: false, default: 1440
    end

    create constraint(:online_booking_hours, :valid_online_booking_window,
             check: "from_minute >= 0 AND to_minute <= 1440 AND from_minute < to_minute"
           )
  end
end

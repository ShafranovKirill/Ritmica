defmodule Ritmica.Repo.Migrations.AddBookingSeats do
  use Ecto.Migration

  def change do
    alter table(:bookings) do
      add :seats, :integer, default: 1, null: false
    end

    alter table(:class_sessions) do
      add :public_booking_mode, :string, default: "online", null: false
    end

    create constraint(:class_sessions, :class_sessions_public_booking_mode,
             check: "public_booking_mode IN ('online', 'phone', 'hidden')"
           )

    create constraint(:bookings, :bookings_valid_seats,
             check: "seats > 0 AND (session_id IS NOT NULL OR seats = 1)"
           )
  end
end

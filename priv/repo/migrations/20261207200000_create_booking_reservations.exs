defmodule Ritmica.Repo.Migrations.CreateBookingReservations do
  use Ecto.Migration

  def change do
    create table(:booking_reservations) do
      add :organization_id, references(:organizations), null: false

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        null: false

      add :parent_booking_id, references(:bookings, with: [organization_id: :organization_id]),
        null: false

      add :occupancy_id,
          references(:performer_occupancies, with: [organization_id: :organization_id]),
          null: false

      add :service_id, references(:services, with: [organization_id: :organization_id]),
        null: false

      add :performer_id,
          references(:performer_branches,
            column: :performer_id,
            with: [organization_id: :organization_id, branch_id: :branch_id]
          ),
          null: false

      add :starts_at, :utc_datetime_usec, null: false
      add :ends_at, :utc_datetime_usec, null: false
      add :buffer_after_minutes, :integer, null: false
      add :cancelled_at, :utc_datetime_usec
      add :converted_booking_id, references(:bookings, with: [organization_id: :organization_id])
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:booking_reservations, [:occupancy_id])

    create index(:booking_reservations, [:branch_id, :starts_at],
             where: "cancelled_at IS NULL AND converted_booking_id IS NULL"
           )
  end
end

defmodule Ritmica.Repo.Migrations.CreateBookings do
  use Ecto.Migration

  def change do
    create table(:bookings) do
      add :organization_id, :bigint, null: false

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        null: false

      add :service_id, references(:services, with: [organization_id: :organization_id]),
        null: false

      add :customer_id, references(:customers, with: [organization_id: :organization_id]),
        null: false

      add :performer_id,
          references(:performer_branches,
            column: :performer_id,
            with: [organization_id: :organization_id, branch_id: :branch_id]
          )

      add :session_id,
          references(:class_sessions,
            with: [
              organization_id: :organization_id,
              branch_id: :branch_id,
              service_id: :service_id
            ]
          )

      add :occupancy_id,
          references(:performer_occupancies, with: [organization_id: :organization_id])

      add :rescheduled_from_id, :bigint
      add :actor_id, references(:accounts)
      add :source, :string, null: false
      add :status, :string, null: false, default: "confirmed"
      add :starts_at, :utc_datetime_usec, null: false
      add :ends_at, :utc_datetime_usec, null: false
      add :price_minor, :bigint, null: false
      add :currency, :string, null: false
      add :terms, :map, null: false
      add :comment, :text
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:bookings, [:organization_id, :id])
    create unique_index(:bookings, [:occupancy_id])
    create unique_index(:bookings, [:rescheduled_from_id])
    create unique_index(:bookings, [:session_id, :customer_id], where: "status != 'cancelled'")
    create index(:bookings, [:organization_id, :branch_id, :starts_at])
    create index(:bookings, [:organization_id, :customer_id, :starts_at])

    alter table(:bookings) do
      modify :rescheduled_from_id,
             references(:bookings, with: [organization_id: :organization_id]), from: :bigint
    end

    create constraint(:bookings, :booking_shape,
             check: """
             ((session_id IS NULL AND occupancy_id IS NOT NULL AND performer_id IS NOT NULL)
               OR (session_id IS NOT NULL AND occupancy_id IS NULL AND performer_id IS NULL))
             AND status IN ('confirmed', 'cancelled', 'completed', 'no_show')
             AND source IN ('staff', 'guest', 'customer')
             AND starts_at < ends_at AND price_minor >= 0 AND currency ~ '^[A-Z]{3}$'
             """
           )

    create table(:booking_commands, primary_key: false) do
      add :organization_id, references(:organizations), primary_key: true
      add :operation, :string, primary_key: true
      add :key, :string, primary_key: true
      add :fingerprint, :binary, null: false
      add :result, :map
    end

    create table(:booking_events) do
      add :organization_id, :bigint, null: false

      add :booking_id, references(:bookings, with: [organization_id: :organization_id]),
        null: false

      add :related_booking_id, references(:bookings, with: [organization_id: :organization_id])
      add :actor_id, references(:accounts)
      add :initiative, :string, null: false
      add :kind, :string, null: false
      add :reason, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:booking_events, [:organization_id, :booking_id, :id])

    alter table(:notes) do
      add :booking_id, references(:bookings, with: [organization_id: :organization_id])
      add :session_id, :bigint
      add :series_id, :bigint
    end

    for table <- [:class_sessions, :class_series] do
      create unique_index(table, [:organization_id, :id])
    end

    alter table(:notes) do
      modify :session_id, references(:class_sessions, with: [organization_id: :organization_id]),
        from: :bigint

      modify :series_id, references(:class_series, with: [organization_id: :organization_id]),
        from: :bigint
    end

    execute(
      "ALTER TABLE notes DROP CONSTRAINT one_note_subject",
      """
      ALTER TABLE notes ADD CONSTRAINT one_note_subject
      CHECK (num_nonnulls(branch_id, performer_id, service_id, customer_id) = 1)
      """
    )

    create constraint(:notes, :one_note_subject,
             check:
               "num_nonnulls(branch_id, performer_id, service_id, customer_id, booking_id, session_id, series_id) = 1"
           )

    for field <- [:booking_id, :session_id, :series_id] do
      create index(:notes, [:organization_id, field, :id])
    end
  end
end

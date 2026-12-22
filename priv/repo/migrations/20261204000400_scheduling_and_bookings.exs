defmodule Ritmica.Repo.Migrations.SchedulingAndBookings do
  use Ecto.Migration

  def up do
    create_schedules()
    create_bookings()
    create_online_booking_hours()
    add_online_booking_window()
    add_break_occurrence_exceptions()
    create_booking_series_templates()
  end

  defp create_schedules do
    execute("CREATE EXTENSION IF NOT EXISTS btree_gist", "SELECT 1")

    alter table(:branches) do
      add :booking_step_minutes, :integer, null: false, default: 15
      add :booking_horizon_days, :integer, null: false, default: 60
      add :booking_notice_minutes, :integer, null: false, default: 0
      add :cancellation_notice_minutes, :integer, null: false, default: 0
    end

    create constraint(:branches, :booking_policy,
             check:
               "booking_step_minutes BETWEEN 1 AND 1440 AND booking_horizon_days >= 0 AND booking_notice_minutes >= 0 AND cancellation_notice_minutes >= 0"
           )

    create table(:schedule_rules) do
      add :organization_id, :bigint, null: false
      add :branch_id, :bigint, null: false
      add :performer_id, assignment(), null: false
      add :kind, :string, null: false
      add :day, :date
      add :weekday, :integer
      add :starts_at, :time
      add :ends_at, :time
      timestamps(type: :utc_datetime_usec)
    end

    create index(:schedule_rules, [:organization_id, :branch_id, :performer_id, :day, :weekday],
             name: :schedule_rules_local_day_index
           )

    create constraint(:schedule_rules, :schedule_rule_shape,
             check: """
             num_nonnulls(day, weekday) = 1 AND (weekday IS NULL OR weekday BETWEEN 1 AND 7)
             AND ((kind IN ('shift', 'break') AND starts_at IS NOT NULL AND ends_at IS NOT NULL)
               OR (kind = 'closed' AND starts_at IS NULL AND ends_at IS NULL))
             """
           )

    create table(:availability_days) do
      add :organization_id, :bigint, null: false
      add :branch_id, :bigint, null: false
      add :performer_id, assignment(), null: false
      add :day, :date, null: false
      add :revision, :bigint, null: false, default: 1
      add :projected_revision, :bigint
      add :intervals, {:array, :map}
    end

    create unique_index(:availability_days, [:organization_id, :branch_id, :performer_id, :day],
             name: :availability_days_local_day_index
           )

    create index(:availability_days, [:organization_id, :performer_id, :day])

    create table(:performer_occupancies) do
      add :organization_id, :bigint, null: false
      add :branch_id, :bigint, null: false
      add :performer_id, assignment(), null: false
      add :starts_at, :utc_datetime_usec, null: false
      add :ends_at, :utc_datetime_usec, null: false
      add :active, :boolean, null: false, default: true
    end

    create unique_index(:performer_occupancies, [:organization_id, :id])

    create index(:performer_occupancies, [:organization_id, :performer_id, :starts_at],
             name: :performer_occupancies_active_start_index,
             where: "active"
           )

    create constraint(:performer_occupancies, :occupancy_interval, check: "starts_at < ends_at")

    execute(
      """
      ALTER TABLE performer_occupancies ADD CONSTRAINT performer_occupancies_no_overlap
        EXCLUDE USING gist (organization_id WITH =, performer_id WITH =,
          tsrange(starts_at, ends_at, '[)') WITH &&) WHERE (active)
      """,
      "ALTER TABLE performer_occupancies DROP CONSTRAINT performer_occupancies_no_overlap"
    )

    create table(:class_series) do
      add :organization_id, :bigint, null: false

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        null: false

      add :service_id, references(:services, with: [organization_id: :organization_id]),
        null: false

      add :name, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:class_series, [:organization_id, :branch_id, :service_id, :id])

    create table(:class_sessions) do
      add :organization_id, :bigint, null: false
      add :branch_id, :bigint, null: false
      add :service_id, :bigint, null: false

      add :series_id,
          references(:class_series,
            with: [
              organization_id: :organization_id,
              branch_id: :branch_id,
              service_id: :service_id
            ]
          ),
          null: false

      add :performer_id, assignment(), null: false

      add :occupancy_id,
          references(:performer_occupancies, with: [organization_id: :organization_id]),
          null: false

      add :starts_at, :utc_datetime_usec, null: false
      add :ends_at, :utc_datetime_usec, null: false
      add :buffer_before_minutes, :integer, null: false
      add :buffer_after_minutes, :integer, null: false
      add :capacity, :integer, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:class_sessions, [:organization_id, :branch_id, :service_id, :id])
    create unique_index(:class_sessions, [:series_id, :starts_at])
    create unique_index(:class_sessions, [:occupancy_id])
    create index(:class_sessions, [:organization_id, :branch_id, :starts_at])

    create constraint(:class_sessions, :session_shape,
             check:
               "starts_at < ends_at AND capacity > 0 AND buffer_before_minutes >= 0 AND buffer_after_minutes >= 0"
           )
  end

  defp assignment do
    references(:performer_branches,
      column: :performer_id,
      with: [organization_id: :organization_id, branch_id: :branch_id]
    )
  end

  defp create_bookings do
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

  defp create_online_booking_hours do
    create table(:online_booking_hours) do
      add :branch_id, references(:branches, on_delete: :delete_all), null: false
      add :performer_id, references(:performers, on_delete: :delete_all), null: false
      add :day, :date, null: false
      add :minutes, {:array, :integer}, null: false
    end

    create unique_index(:online_booking_hours, [:branch_id, :performer_id, :day])
  end

  defp add_online_booking_window do
    alter table(:online_booking_hours) do
      add :from_minute, :integer, null: false, default: 0
      add :to_minute, :integer, null: false, default: 1440
    end

    create constraint(:online_booking_hours, :valid_online_booking_window,
             check: "from_minute >= 0 AND to_minute <= 1440 AND from_minute < to_minute"
           )
  end

  defp add_break_occurrence_exceptions do
    alter table(:schedule_rules) do
      add :source_rule_id, references(:schedule_rules, on_delete: :delete_all)
    end

    create unique_index(:schedule_rules, [:source_rule_id, :day])
    drop constraint(:schedule_rules, :schedule_rule_shape)

    create constraint(:schedule_rules, :schedule_rule_shape,
             check: """
             num_nonnulls(day, weekday) = 1 AND (weekday IS NULL OR weekday BETWEEN 1 AND 7)
             AND ((kind IN ('shift', 'break') AND starts_at IS NOT NULL AND ends_at IS NOT NULL AND source_rule_id IS NULL)
               OR (kind = 'closed' AND starts_at IS NULL AND ends_at IS NULL AND source_rule_id IS NULL)
               OR (kind = 'skip_break' AND day IS NOT NULL AND starts_at IS NULL AND ends_at IS NULL AND source_rule_id IS NOT NULL))
             """
           )
  end

  defp create_booking_series_templates do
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

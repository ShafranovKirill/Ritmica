defmodule Ritmica.Repo.Migrations.CreateSchedules do
  use Ecto.Migration

  def change do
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
end

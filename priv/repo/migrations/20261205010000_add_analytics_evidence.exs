defmodule Ritmica.Repo.Migrations.AddAnalyticsEvidence do
  use Ecto.Migration

  def change do
    alter table(:class_sessions) do
      add :attendance_closed_at, :utc_datetime_usec
      add :attendance_capacity, :integer
    end

    create constraint(:class_sessions, :class_sessions_attendance_snapshot,
             check:
               "(attendance_closed_at IS NULL AND attendance_capacity IS NULL) OR (attendance_closed_at IS NOT NULL AND attendance_capacity IS NOT NULL AND attendance_capacity > 0)"
           )

    alter table(:organizations) do
      add :renewal_tracking_since, :utc_datetime_usec,
        null: false,
        default: fragment("timezone('UTC', now())")
    end

    alter table(:visit_passes) do
      add :renewed_from_id, references(:visit_passes, with: [organization_id: :organization_id])
    end

    create index(:visit_passes, [:renewed_from_id])
  end
end

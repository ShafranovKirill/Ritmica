defmodule Ritmica.Repo.Migrations.CreateStaffPersonnel do
  use Ecto.Migration

  def change do
    create table(:staff_personnel) do
      add :organization_id, references(:organizations), null: false
      add :performer_id, references(:performers, with: [organization_id: :organization_id])
      add :membership_id, references(:memberships, with: [organization_id: :organization_id])
      add :first_name, :string
      add :last_name, :string
      add :middle_name, :string
      add :hired_on, :date
      add :permit_expires_on, :date
      add :phone, :string
      add :citizenship, :string
      add :gender, :string, null: false, default: "unknown"
      add :passport, :text
      add :tax_id, :string
      add :insurance_number, :string
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:staff_personnel, :one_staff_target,
             check: "num_nonnulls(performer_id, membership_id) = 1"
           )

    create unique_index(:staff_personnel, [:organization_id, :performer_id])
    create unique_index(:staff_personnel, [:organization_id, :membership_id])
  end
end

defmodule Ritmica.Repo.Migrations.CreatePayrollRules do
  use Ecto.Migration

  def change do
    create table(:payroll_rules) do
      add :organization_id, references(:organizations), null: false
      add :name, :string, null: false
      add :starts_on, :date, null: false
      add :ends_on, :date
      add :description, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:payroll_rules, [:organization_id, :name, :starts_on],
             name: :payroll_rule_identity
           )

    create constraint(:payroll_rules, :payroll_rule_dates, check: "ends_on >= starts_on")
  end
end

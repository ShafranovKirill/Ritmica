defmodule Ritmica.Repo.Migrations.OnboardingDrafts do
  use Ecto.Migration

  def change do
    create table(:onboarding_drafts) do
      add :step, :integer, null: false, default: 1
      add :data, :map, null: false, default: %{}
      add :revision, :bigint, null: false, default: 1
      add :actor_id, references(:accounts), null: false
      add :organization_id, references(:organizations)
      add :branch_id, references(:branches)
      add :invitation_id, references(:invitations)
      add :finish_key, :string
      timestamps(type: :utc_datetime_usec)
    end

    create index(:onboarding_drafts, [:updated_at, :id], where: "organization_id IS NULL")
  end
end

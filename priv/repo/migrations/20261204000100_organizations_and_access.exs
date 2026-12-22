defmodule Ritmica.Repo.Migrations.OrganizationsAndAccess do
  use Ecto.Migration

  def change do
    create_organizations_and_access()
    onboarding_drafts()
    onboarding_contact_details()
  end

  defp create_organizations_and_access do
    create table(:accounts) do
      add :name, :string, null: false
      add :operator, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    create table(:organizations) do
      add :name, :string, null: false
      add :slug, :string, null: false
      add :created_by_id, references(:accounts), null: false
      add :creation_key, :string, null: false
      add :creation_fingerprint, :binary, null: false
      add :enabled_blocks, {:array, :string}, null: false, default: []
      add :catalog_public, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:organizations, [:slug])
    create unique_index(:organizations, [:created_by_id, :creation_key])

    create constraint(:organizations, :organization_slug,
             check: "slug ~ '^[a-z0-9]([a-z0-9-]*[a-z0-9])?$' AND length(slug) <= 63"
           )

    create table(:onboarding_cards, primary_key: false) do
      add :organization_id, references(:organizations), primary_key: true
      add :contact_name, :string, null: false
      add :phone, :string
      add :email, :string
      add :internal_note, :text
      timestamps(type: :utc_datetime_usec)
    end

    create table(:branches) do
      add :organization_id, references(:organizations), null: false
      add :name, :string, null: false
      add :time_zone, :string, null: false
      add :address, :string
      add :default, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:branches, [:organization_id, :id])
    create unique_index(:branches, [:organization_id], where: ~s("default"))

    create table(:memberships) do
      add :organization_id, references(:organizations), null: false
      add :account_id, references(:accounts), null: false
      add :role, :string, null: false
      add :view_contacts, :boolean, null: false, default: false
      add :revoked_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:memberships, [:organization_id, :account_id])
    create unique_index(:memberships, [:organization_id, :id])

    create constraint(:memberships, :membership_role,
             check: "role IN ('owner', 'admin', 'performer')"
           )

    create table(:invitations) do
      add :organization_id, references(:organizations), null: false
      add :account_id, references(:accounts), null: false
      add :invited_by_id, references(:accounts), null: false
      add :role, :string, null: false
      add :view_contacts, :boolean, null: false, default: false
      add :token_hash, :binary, null: false
      add :expires_at, :utc_datetime_usec, null: false
      add :accepted_at, :utc_datetime_usec
      add :revoked_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:invitations, [:token_hash])
    create unique_index(:invitations, [:organization_id, :id])
    create index(:invitations, [:organization_id, :account_id])

    create constraint(:invitations, :invitation_role,
             check: "role IN ('owner', 'admin', 'performer')"
           )

    create table(:invitation_branches, primary_key: false) do
      add :organization_id, references(:organizations), primary_key: true

      add :invitation_id, references(:invitations, with: [organization_id: :organization_id]),
        primary_key: true

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        primary_key: true
    end

    create table(:membership_branches, primary_key: false) do
      add :organization_id, references(:organizations), primary_key: true

      add :membership_id, references(:memberships, with: [organization_id: :organization_id]),
        primary_key: true

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        primary_key: true
    end

    create table(:audit_events) do
      add :organization_id, references(:organizations)
      add :actor_id, references(:accounts), null: false
      add :action, :string, null: false
      add :subject_id, :bigint
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:audit_events, [:organization_id, :id])
    create index(:audit_events, [:actor_id, :id])
  end

  defp onboarding_drafts do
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

  defp onboarding_contact_details do
    alter table(:onboarding_cards) do
      add :position, :string
      add :secondary_contact, :string
      add :preferred_channel, :string
    end
  end
end

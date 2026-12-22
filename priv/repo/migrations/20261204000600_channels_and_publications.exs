defmodule Ritmica.Repo.Migrations.ChannelsAndPublications do
  use Ecto.Migration

  def change do
    create_channels()
    site_release()
  end

  defp create_channels do
    execute(
      "ALTER TABLE customer_consents ALTER COLUMN actor_id DROP NOT NULL",
      "ALTER TABLE customer_consents ALTER COLUMN actor_id SET NOT NULL"
    )

    alter table(:memberships) do
      add :manage_notifications, :boolean, null: false, default: false
    end

    create table(:publication_versions) do
      add :organization_id, references(:organizations), null: false
      add :content, :map, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:publication_versions, [:organization_id, :id])

    create table(:publications, primary_key: false) do
      add :organization_id, references(:organizations), primary_key: true
      add :draft, :map, null: false

      add :version_id,
          references(:publication_versions, with: [organization_id: :organization_id])
    end

    create table(:client_credentials) do
      add :organization_id, references(:organizations), null: false
      add :account_id, references(:accounts), null: false
      add :provider, :string, null: false
      add :subject, :string, null: false
    end

    create unique_index(:client_credentials, [:organization_id, :provider, :subject])

    create table(:client_flows) do
      add :organization_id, references(:organizations), null: false
      add :token_hash, :binary, null: false
      add :return_to, :text, null: false
      add :selection, :map, null: false
      add :purpose, :string, null: false, default: "booking"
      add :expires_at, :utc_datetime_usec, null: false
      add :account_id, references(:accounts)
      add :phone, :string
      add :contact_source, :string
      add :social_provider, :string
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:client_flows, [:token_hash])
    create index(:client_flows, [:expires_at])
    create index(:client_flows, [:organization_id])

    create table(:client_attempts) do
      add :flow_id, references(:client_flows, on_delete: :delete_all), null: false
      add :provider, :string, null: false
      add :state, :string, null: false
      add :launch_hash, :binary
      add :callback_hash, :binary
      add :status, :string, null: false
      add :tries, :integer, null: false, default: 0
      add :polled_at, :utc_datetime_usec
      add :expires_at, :utc_datetime_usec, null: false
      add :phone, :string
      add :code_digest, :binary
      add :provider_data, :map, null: false, default: %{}
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:client_attempts, [:state])
    create unique_index(:client_attempts, [:launch_hash])
    create index(:client_attempts, [:phone, :inserted_at])
    create index(:client_attempts, [:flow_id, :inserted_at])

    create table(:calendar_links) do
      add :organization_id, references(:organizations), null: false
      add :account_id, references(:accounts), null: false
      add :token_hash, :binary, null: false
    end

    create unique_index(:calendar_links, [:organization_id, :account_id])
    create unique_index(:calendar_links, [:token_hash])

    alter table(:class_sessions) do
      add :cancelled_at, :utc_datetime_usec
    end

    create table(:notification_rules) do
      add :organization_id, references(:organizations), null: false
      add :event, :string, null: false
      add :channel, :string, null: false
      add :enabled, :boolean, null: false
      add :lead_minutes, :integer, null: false
    end

    create unique_index(:notification_rules, [:organization_id, :event, :channel])

    create table(:notification_deliveries) do
      add :rule_id, references(:notification_rules), null: false
      add :event_id, references(:booking_events), null: false
      add :status, :string, null: false
      add :provider_id, :string
      add :due_at, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:notification_deliveries, [:rule_id, :event_id])
    create index(:notification_deliveries, [:event_id])

    create table(:wait_entries) do
      add :organization_id, references(:organizations), null: false

      add :customer_id, references(:customers, with: [organization_id: :organization_id]),
        null: false

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        null: false

      add :service_id, references(:services, with: [organization_id: :organization_id]),
        null: false

      add :performer_id, references(:performers, with: [organization_id: :organization_id])
      add :from_date, :date, null: false
      add :to_date, :date, null: false
      add :closed_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:wait_entries, [:organization_id, :branch_id, :service_id],
             where: "closed_at IS NULL"
           )

    create table(:wait_invitations) do
      add :entry_id, references(:wait_entries), null: false
      add :token_hash, :binary, null: false
      add :performer_id, references(:performers), null: false
      add :starts_at, :utc_datetime_usec, null: false
    end

    create unique_index(:wait_invitations, [:token_hash])
  end

  defp site_release do
    alter table(:publications) do
      add :revision, :bigint, null: false, default: 1
      add :ready_revision, :bigint
      add :ready_by, references(:accounts)
      add :ready_at, :utc_datetime_usec
      add :ready_source, :string
      add :ready_reason, :text
      add :draft_by, references(:accounts)
      add :draft_at, :utc_datetime_usec
    end

    alter table(:publication_versions) do
      add :draft_revision, :bigint
      add :release_key, :string
      add :release_actor_id, references(:accounts)
      add :release_url, :text
    end

    create unique_index(
             :publication_versions,
             [:organization_id, :release_actor_id, :release_key],
             where: "release_key IS NOT NULL"
           )

    create table(:site_addresses) do
      add :organization_id, references(:organizations, on_delete: :delete_all), null: false
      add :host, :text, null: false
      add :kind, :string, null: false
      add :ownership, :string, null: false, default: "pending"
      add :dns, :string, null: false, default: "pending"
      add :https, :string, null: false, default: "pending"
      add :verification_token, :string, null: false
      add :verified_at, :utc_datetime_usec
      add :primary, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:site_addresses, [:host])

    create unique_index(:site_addresses, [:organization_id],
             where: ~s("primary"),
             name: :site_addresses_one_primary
           )
  end
end

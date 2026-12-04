defmodule Ritmica.Repo.Migrations.SystemEmail do
  use Ecto.Migration

  def change do
    execute(
      "ALTER TABLE notification_deliveries ALTER COLUMN rule_id DROP NOT NULL, ALTER COLUMN event_id DROP NOT NULL",
      "ALTER TABLE notification_deliveries ALTER COLUMN rule_id SET NOT NULL, ALTER COLUMN event_id SET NOT NULL"
    )

    alter table(:notification_deliveries) do
      add :system_purpose, :string
      add :system_key, :string
      add :email_payload, :binary
      add :email_expires_at, :utc_datetime_usec
      add :email_guard, :map
      add :email_attempts, :integer, null: false, default: 0
      add :email_result, :string
      add :email_recipient, :string
      add :email_template_version, :string
      add :email_postbox_id, :string
    end

    create unique_index(:notification_deliveries, [:system_purpose, :system_key],
             where: "system_purpose IS NOT NULL"
           )

    create constraint(:notification_deliveries, :notification_delivery_source,
             check: """
             (rule_id IS NOT NULL AND event_id IS NOT NULL AND system_purpose IS NULL AND system_key IS NULL)
             OR
             (rule_id IS NULL AND event_id IS NULL AND system_purpose IS NOT NULL AND system_key IS NOT NULL)
             """
           )

    create table(:email_challenges, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :flow_id, references(:client_flows, on_delete: :delete_all), null: false
      add :organization_id, references(:organizations), null: false
      add :account_id, references(:accounts)
      add :purpose, :string, null: false
      add :address_key, :binary, null: false
      add :ip_key, :binary, null: false
      add :address_payload, :binary
      add :digest, :binary
      add :context, :map, null: false, default: %{}
      add :status, :string, null: false
      add :deliverable, :boolean, null: false
      add :tries, :integer, null: false, default: 0
      add :expires_at, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:email_challenges, [:address_key, :inserted_at])
    create index(:email_challenges, [:ip_key, :inserted_at])
    create index(:email_challenges, [:flow_id, :inserted_at])
    create index(:email_challenges, [:organization_id, :inserted_at])

    create table(:email_audit_events) do
      add :account_id, references(:accounts)
      add :organization_id, references(:organizations)
      add :operation_id, :uuid
      add :purpose, :string, null: false
      add :outcome, :string, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:email_audit_events, [:operation_id])

    create table(:email_challenge_failures) do
      add :address_key, :binary, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:email_challenge_failures, [:address_key, :inserted_at])
    create index(:email_challenge_failures, [:inserted_at])
  end
end

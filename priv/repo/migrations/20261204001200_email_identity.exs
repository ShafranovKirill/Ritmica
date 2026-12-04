defmodule Ritmica.Repo.Migrations.EmailIdentity do
  use Ecto.Migration

  def change do
    alter table(:accounts) do
      add :client_session_version, :bigint, null: false, default: 0
    end

    alter table(:client_flows) do
      add :session_version, :bigint, null: false, default: 0
      add :authenticated_at, :utc_datetime_usec
      add :authentication_method, :string
    end

    create table(:client_email_credentials) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :address, :text, null: false
      add :normalized, :text, null: false
      add :version, :uuid, null: false
      add :verified_at, :utc_datetime_usec, null: false
      add :revoked_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:client_email_credentials, [:account_id], where: "revoked_at IS NULL")
    create unique_index(:client_email_credentials, [:normalized], where: "revoked_at IS NULL")

    create table(:client_email_changes, primary_key: false) do
      add :flow_id, references(:client_flows, on_delete: :delete_all), primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :credential_version, :uuid, null: false
      add :new_address, :text, null: false
      add :normalized, :text, null: false
      add :approved, :boolean, null: false, default: false
      add :expires_at, :utc_datetime_usec, null: false
      add :operation, :uuid, null: false
    end
  end
end

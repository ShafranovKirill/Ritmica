defmodule Ritmica.Repo.Migrations.WorkplaceLogin do
  use Ecto.Migration

  def change do
    create table(:workplace_credentials, primary_key: false) do
      add :account_id, references(:accounts, on_delete: :delete_all), primary_key: true
      add :address, :text, null: false
    end

    create unique_index(:workplace_credentials, [:address])

    create table(:workplace_challenges, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all)
      add :address_key, :binary, null: false
      add :ip_key, :binary, null: false
      add :browser_key, :binary, null: false
      add :digest, :binary, null: false
      add :purpose, :string, null: false
      add :tries, :integer, null: false, default: 0
      add :used_at, :utc_datetime_usec
      add :expires_at, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:workplace_challenges, [:address_key, :inserted_at])
    create index(:workplace_challenges, [:ip_key, :inserted_at])

    create table(:workplace_sessions, primary_key: false) do
      add :digest, :binary, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :purpose, :string, null: false
      add :expires_at, :utc_datetime_usec, null: false
      add :revoked_at, :utc_datetime_usec
    end

    create index(:workplace_sessions, [:account_id])
  end
end

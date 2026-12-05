defmodule Ritmica.Repo.Migrations.AddWorkplacePasswords do
  use Ecto.Migration

  def change do
    alter table(:workplace_credentials) do
      add :password_hash, :binary
      add :password_failures, :integer, default: 0, null: false
      add :last_failure, :utc_datetime_usec
    end
  end
end

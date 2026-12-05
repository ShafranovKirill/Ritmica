defmodule Ritmica.Repo.Migrations.AddWorkplaceRecoveryPhone do
  use Ecto.Migration

  def change do
    alter table(:workplace_credentials) do
      add :verified_recovery_phone, :string
    end

    create unique_index(:workplace_credentials, [:verified_recovery_phone])
  end
end

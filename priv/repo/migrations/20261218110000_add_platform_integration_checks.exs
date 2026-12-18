defmodule Ritmica.Repo.Migrations.AddPlatformIntegrationChecks do
  use Ecto.Migration

  def change do
    alter table(:platform_integrations) do
      add :settings_revision, :uuid, null: false, default: fragment("gen_random_uuid()")
      add :check_status, :string
      add :checked_at, :utc_datetime_usec
    end
  end
end

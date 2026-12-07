defmodule Ritmica.Repo.Migrations.CreatePlatformIntegrations do
  use Ecto.Migration

  def change do
    create table(:platform_integrations, primary_key: false) do
      add :provider, :string, primary_key: true
      add :payload, :binary, null: false
    end
  end
end

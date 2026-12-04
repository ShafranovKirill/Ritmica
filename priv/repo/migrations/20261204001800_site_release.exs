defmodule Ritmica.Repo.Migrations.SiteRelease do
  use Ecto.Migration

  def change do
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

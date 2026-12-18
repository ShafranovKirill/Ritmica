defmodule Ritmica.Repo.Migrations.CreateMediaAssets do
  use Ecto.Migration

  def change do
    create table(:media_assets, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :organization_id, :bigint, null: false
      add :actor_id, :bigint
      add :performer_id, :bigint
      add :preset, :string, null: false
      add :preset_version, :integer, null: false
      add :status, :string, null: false
      add :mime_type, :string, null: false
      add :size, :bigint, null: false
      add :crop, :map, null: false
      add :source_key, :text, null: false
      add :staging_key, :text
      add :source_etag, :text
      add :legacy_digest, :binary
      add :variants, :map, null: false, default: %{}
      add :error, :text
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:media_assets, :media_assets_positive_size,
             check: "size > 0 AND size <= 10000000"
           )

    create constraint(:media_assets, :media_assets_status,
             check:
               "status IN ('uploading','uploaded','pending','ready','failed','superseded','retired')"
           )

    create index(:media_assets, [:organization_id, :performer_id, :status])
    create index(:media_assets, [:status, :updated_at])
    create index(:media_assets, [:source_key])

    create unique_index(:media_assets, [:organization_id, :performer_id, :preset],
             where: "status = 'ready'",
             name: :media_assets_one_ready
           )

    create unique_index(:media_assets, [:organization_id, :performer_id, :preset],
             where: "status IN ('pending', 'failed')",
             name: :media_assets_one_pending
           )

    if role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE") do
      %{rows: [[quoted_role]]} = repo().query!("SELECT quote_ident($1)", [role])

      execute(
        "GRANT SELECT, INSERT, UPDATE, DELETE ON public.media_assets TO #{quoted_role}",
        "REVOKE SELECT, INSERT, UPDATE, DELETE ON public.media_assets FROM #{quoted_role}"
      )
    end
  end
end

defmodule Ritmica.Repo.Migrations.CreateUndoReceipts do
  use Ecto.Migration

  def change do
    create table(:undo_receipts) do
      add :token_digest, :binary, null: false
      add :organization_id, references(:organizations), null: false
      add :actor_id, references(:accounts), null: false
      add :kind, :string, null: false
      add :subject_id, :bigint, null: false
      add :before, :map
      add :after, :map, null: false
      add :expires_at, :utc_datetime_usec, null: false
      add :used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:undo_receipts, [:token_digest])
    create index(:undo_receipts, [:organization_id, :subject_id])
  end
end

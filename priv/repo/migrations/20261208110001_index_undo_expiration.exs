defmodule Ritmica.Repo.Migrations.IndexUndoExpiration do
  use Ecto.Migration

  def change do
    create index(:undo_receipts, [:expires_at])
  end
end

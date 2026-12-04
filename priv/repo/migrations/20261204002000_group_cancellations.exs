defmodule Ritmica.Repo.Migrations.GroupCancellations do
  use Ecto.Migration

  def change do
    alter table(:shift_cancellations) do
      add :session_id, references(:class_sessions, with: [organization_id: :organization_id])
      add :reason, :text
    end
  end
end

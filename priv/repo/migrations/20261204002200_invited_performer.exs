defmodule Ritmica.Repo.Migrations.InvitedPerformer do
  use Ecto.Migration

  def change do
    alter table(:invitations) do
      add :performer_id, references(:performers, with: [organization_id: :organization_id])
    end
  end
end

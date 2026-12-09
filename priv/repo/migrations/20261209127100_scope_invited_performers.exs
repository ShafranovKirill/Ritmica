defmodule Ritmica.Repo.Migrations.ScopeInvitedPerformers do
  use Ecto.Migration

  def change do
    alter table(:invitations, prefix: "public") do
      add :studio_performer_id, :bigint
    end

    create constraint(:invitations, :invited_performer_has_one_source,
             prefix: "public",
             check: "performer_id IS NULL OR studio_performer_id IS NULL"
           )
  end
end

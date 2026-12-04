defmodule Ritmica.Repo.Migrations.AdminPermissions do
  use Ecto.Migration

  def change do
    alter table(:memberships) do
      add :cancel_in_bulk, :boolean, null: false, default: false
    end

    create constraint(:memberships, :bulk_cancellation_for_admins,
             check: "NOT cancel_in_bulk OR role = 'admin'"
           )
  end
end

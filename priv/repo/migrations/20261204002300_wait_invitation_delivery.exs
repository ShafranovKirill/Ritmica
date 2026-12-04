defmodule Ritmica.Repo.Migrations.WaitInvitationDelivery do
  use Ecto.Migration

  def change do
    alter table(:wait_invitations) do
      add :delivery_status, :string
      add :requested_at, :utc_datetime_usec
      add :recipient_digest, :binary
      add :recipient_hint, :string
      add :provider_id, :string
    end

    alter table(:notification_deliveries) do
      add :recipient_hint, :string
    end

    create index(:customers, [:organization_id, :branch_id, :id])
    create index(:bookings, [:organization_id, :customer_id, :id])
    create index(:booking_events, [:organization_id, :inserted_at, :id])
  end
end

defmodule Ritmica.Repo.Migrations.VisitEmail do
  use Ecto.Migration

  def change do
    alter table(:booking_events) do
      add :refund_id, references(:payment_refunds)
      add :refund_amount_minor, :bigint
    end

    alter table(:notification_deliveries) do
      add :recipient_version, :string
    end

    create index(:booking_events, [:refund_id])

    create unique_index(:booking_events, [:refund_id, :booking_id, :kind],
             where: "refund_id IS NOT NULL"
           )
  end
end

defmodule Ritmica.Repo.Migrations.VisitCorrections do
  use Ecto.Migration

  def up do
    drop index(:bookings, [:session_id, :customer_id])

    create unique_index(:bookings, [:session_id, :customer_id],
             where: "status IN ('confirmed', 'completed')"
           )

    drop constraint(:payment_decisions, :payment_decisions_shape)

    create constraint(:payment_decisions, :payment_decisions_shape,
             check:
               "initiative IN ('studio', 'customer', 'no_show') AND status IN ('automatic', 'review', 'approved', 'superseded') AND suggested_minor >= 0 AND approved_minor >= 0"
           )

    alter table(:booking_events) do
      add :change, :map
    end
  end

  def down do
    execute("UPDATE payment_decisions SET status = 'approved' WHERE status = 'superseded'")
    drop constraint(:payment_decisions, :payment_decisions_shape)

    create constraint(:payment_decisions, :payment_decisions_shape,
             check:
               "initiative IN ('studio', 'customer', 'no_show') AND status IN ('automatic', 'review', 'approved') AND suggested_minor >= 0 AND approved_minor >= 0"
           )

    drop index(:bookings, [:session_id, :customer_id])
    create unique_index(:bookings, [:session_id, :customer_id], where: "status != 'cancelled'")

    alter table(:booking_events) do
      remove :change
    end
  end
end

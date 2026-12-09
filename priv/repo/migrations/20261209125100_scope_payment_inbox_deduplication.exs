defmodule Ritmica.Repo.Migrations.ScopePaymentInboxDeduplication do
  use Ecto.Migration

  def up do
    drop constraint(:payment_inbox, :payment_inbox_store_id_fkey)

    execute("""
    ALTER TABLE public.payment_inbox
    ADD CONSTRAINT payment_inbox_store_route_fkey
      FOREIGN KEY (organization_id, store_id)
      REFERENCES platform.payment_store_routes (organization_id, store_id)
    """)

    drop unique_index(:payment_inbox, [:store_id, :event, :external_id])
    create unique_index(:payment_inbox, [:organization_id, :store_id, :event, :external_id])
  end

  def down do
    drop unique_index(:payment_inbox, [:organization_id, :store_id, :event, :external_id])
    create unique_index(:payment_inbox, [:store_id, :event, :external_id])

    execute("""
    ALTER TABLE public.payment_inbox
    DROP CONSTRAINT payment_inbox_store_route_fkey
    """)

    execute("""
    ALTER TABLE public.payment_inbox
    ADD CONSTRAINT payment_inbox_store_id_fkey
      FOREIGN KEY (organization_id, store_id)
      REFERENCES public.payment_stores (organization_id, id)
    """)
  end
end

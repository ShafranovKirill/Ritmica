defmodule Ritmica.Waitlist.Entry do
  use Ecto.Schema

  schema "wait_entries" do
    field(:organization_id, :id)
    field(:customer_id, :id)
    field(:branch_id, :id)
    field(:service_id, :id)
    field(:performer_id, :id)
    field(:from_date, :date)
    field(:to_date, :date)
    field(:closed_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec)
  end
end

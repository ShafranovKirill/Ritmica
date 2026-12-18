defmodule Ritmica.Customers.Pricing.Booking do
  @moduledoc "Read-only bookings fields for Customers."
  use Ecto.Schema

  schema "bookings" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:service_id, :id)
    field(:price_minor, :integer)
    field(:currency, :string)
    field(:terms, :map)
  end
end

defmodule Ritmica.Customers.Pricing.Promotion do
  @moduledoc "Read-only promotions fields for Customers."
  use Ecto.Schema

  schema "promotions" do
    field(:organization_id, :id)
    field(:owner_branch_id, :id)
    field(:branch_ids, {:array, :id})
    field(:disabled_branch_ids, {:array, :id})
    field(:name, :string)
    field(:active, :boolean)
    field(:percent, :integer)
    field(:updated_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Customers.Pricing.Discount do
  @moduledoc "Read-only customer_discounts fields for Customers."
  use Ecto.Schema

  schema "customer_discounts" do
    field(:organization_id, :id)
    field(:customer_id, :id)
    field(:service_id, :id)
    field(:name, :string)
    field(:percent, :integer)
    field(:priority, :integer)
    field(:combinable, :boolean)
    field(:revision, :integer)
  end
end

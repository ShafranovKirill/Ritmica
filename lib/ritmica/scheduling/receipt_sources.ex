defmodule Ritmica.Scheduling.BookingReceipt.Branch do
  @moduledoc "Read-only branches projection for Scheduling."
  use Ecto.Schema

  schema "branches" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:address, :string)
    field(:time_zone, :string)
  end
end

defmodule Ritmica.Scheduling.BookingReceipt.Performer do
  @moduledoc "Read-only performers projection for Scheduling."
  use Ecto.Schema

  schema "performers" do
    field(:organization_id, :id)
    field(:name, :string)
  end
end

defmodule Ritmica.Scheduling.BookingReceipt.Service do
  @moduledoc "Read-only services projection for Scheduling."
  use Ecto.Schema

  schema "services" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:public_name, :string)
    field(:public_name_en, :string)
  end
end

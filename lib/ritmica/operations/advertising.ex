defmodule Ritmica.Operations.Delivery do
  @moduledoc "Read-only analytics_deliveries fields for Operations."
  use Ecto.Schema

  schema "analytics_deliveries" do
    field(:organization_id, :id)

    field(:status, Ecto.Enum,
      values: [:pending, :sending, :accepted, :processed, :failed, :unknown, :skipped]
    )
  end
end

defmodule Ritmica.Operations.Import do
  @moduledoc "Read-only direct_imports fields for Operations."
  use Ecto.Schema

  schema "direct_imports" do
    field(:organization_id, :id)
    field(:status, Ecto.Enum, values: [:pending, :complete, :failed, :superseded])
  end
end

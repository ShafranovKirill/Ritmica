defmodule Ritmica.Operations.Recipient do
  @moduledoc "Read-only campaign_recipients fields for Operations."
  use Ecto.Schema

  schema "campaign_recipients" do
    field(:organization_id, :id)

    field(:status, Ecto.Enum,
      values: [:pending, :sending, :accepted, :delivered, :failed, :skipped, :unknown]
    )
  end
end

defmodule Ritmica.Operations.Attempt do
  @moduledoc "Read-only payment_attempts fields for Operations."
  use Ecto.Schema

  schema "payment_attempts" do
    field(:organization_id, :id)
    field(:status, Ecto.Enum, values: [:pending, :succeeded, :canceled, :review])
    field(:kind, Ecto.Enum, values: [:reserve, :link, :cash, :package])
    field(:inserted_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Operations.Receipt do
  @moduledoc "Read-only payment_receipts fields for Operations."
  use Ecto.Schema

  schema "payment_receipts" do
    field(:organization_id, :id)
    field(:status, Ecto.Enum, values: [:pending, :succeeded, :canceled, :review])
  end
end

defmodule Ritmica.Operations.Refund do
  @moduledoc "Read-only payment_refunds fields for Operations."
  use Ecto.Schema

  schema "payment_refunds" do
    field(:organization_id, :id)
    field(:status, Ecto.Enum, values: [:pending, :succeeded, :canceled, :review])
  end
end

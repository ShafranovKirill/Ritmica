defmodule Ritmica.Analytics.Connection do
  use Ecto.Schema

  schema "analytics_connections" do
    field(:organization_id, :id)
    field(:counter_id, :integer)
    field(:goals, :map)
    field(:direct_login, :string)
    field(:secret_ref, :string, redact: true)
    field(:time_zone, :string)
    field(:currency, :string)
    field(:include_vat, :boolean)
    field(:model, :string)
    field(:active, :boolean)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

defmodule Ritmica.Analytics.Attribution do
  use Ecto.Schema

  @primary_key false
  schema "booking_attributions" do
    field(:organization_id, :id)
    field(:booking_id, :id, primary_key: true)
    field(:origin_booking_id, :id)
    field(:connection_id, :id)
    field(:campaign_ref, :integer)
    field(:client_id, :string, redact: true)
    field(:yclid, :string, redact: true)
    field(:tags, :map, redact: true)
  end
end

defmodule Ritmica.Analytics.Delivery do
  use Ecto.Schema

  schema "analytics_deliveries" do
    field(:organization_id, :id)
    field(:event_id, :id)
    field(:connection_id, :id)

    field(:status, Ecto.Enum,
      values: [:pending, :sending, :accepted, :processed, :failed, :unknown, :skipped]
    )

    field(:upload_id, :string)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Analytics.Import do
  use Ecto.Schema

  schema "direct_imports" do
    field(:organization_id, :id)
    field(:connection_id, :id)
    field(:starts_on, :date)
    field(:ends_on, :date)
    field(:status, Ecto.Enum, values: [:pending, :complete, :failed, :superseded])
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Analytics.Cost do
  use Ecto.Schema

  schema "direct_costs" do
    field(:organization_id, :id)
    field(:connection_id, :id)
    field(:campaign_ref, :integer)
    field(:campaign_name, :string)
    field(:day, :date)
    field(:amount_minor, :integer)
  end
end

defmodule Ritmica.Reports.Advertising.Connection do
  @moduledoc "Read-only analytics_connections fields for Reports."
  use Ecto.Schema

  schema "analytics_connections" do
    field(:organization_id, :id)
    field(:currency, :string)
    field(:time_zone, :string)
    field(:model, :string)
    field(:include_vat, :boolean)
    field(:active, :boolean)
  end
end

defmodule Ritmica.Reports.Advertising.Cost do
  @moduledoc "Read-only direct_costs fields for Reports."
  use Ecto.Schema

  schema "direct_costs" do
    field(:organization_id, :id)
    field(:connection_id, :id)
    field(:day, :date)
    field(:amount_minor, :integer)
  end
end

defmodule Ritmica.Reports.Advertising.Attribution do
  @moduledoc "Read-only booking_attributions fields for Reports."
  use Ecto.Schema
  @primary_key false
  schema "booking_attributions" do
    field(:organization_id, :id)
    field(:booking_id, :id, primary_key: true)
    field(:connection_id, :id)
    field(:campaign_ref, :integer)
    field(:tags, :map, redact: true)
    field(:yclid, :string, redact: true)
  end
end

defmodule Ritmica.Reports.Advertising.Import do
  @moduledoc "Read-only direct_imports fields for Reports."
  use Ecto.Schema

  schema "direct_imports" do
    field(:organization_id, :id)
    field(:connection_id, :id)
    field(:starts_on, :date)
    field(:ends_on, :date)
    field(:status, Ecto.Enum, values: [:pending, :complete, :failed, :superseded])
  end
end

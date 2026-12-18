defmodule Ritmica.Analytics.Facts.Connection do
  @moduledoc "Read-only analytics_connections fields for Growth."
  use Ecto.Schema

  schema "analytics_connections" do
    field(:organization_id, :id)
    field(:currency, :string)
    field(:time_zone, :string)
    field(:model, :string)
    field(:include_vat, :boolean)
  end
end

defmodule Ritmica.Analytics.Facts.Cost do
  @moduledoc "Read-only direct_costs fields for Growth."
  use Ecto.Schema

  schema "direct_costs" do
    field(:organization_id, :id)
    field(:connection_id, :id)
    field(:day, :date)
    field(:amount_minor, :integer)
    field(:campaign_name, :string)
    field(:campaign_ref, :integer)
  end
end

defmodule Ritmica.Analytics.Facts.Attribution do
  @moduledoc "Read-only booking_attributions fields for Growth."
  use Ecto.Schema
  @primary_key false
  schema "booking_attributions" do
    field(:organization_id, :id)
    field(:booking_id, :id, primary_key: true)
    field(:connection_id, :id)
    field(:campaign_ref, :integer)
    field(:tags, :map, redact: true)
    field(:origin_booking_id, :id)
  end
end

defmodule Ritmica.Analytics.Facts.Event do
  @moduledoc "Read-only booking_events fields for Growth."
  use Ecto.Schema

  schema "booking_events" do
    field(:organization_id, :id)
    field(:booking_id, :id)

    field(:kind, Ecto.Enum,
      values: [
        :confirmed,
        :cancelled,
        :completed,
        :no_show,
        :rescheduled,
        :comment_changed,
        :comment_undone,
        :details_changed,
        :attendance_changed,
        :attendance_corrected,
        :refund_started,
        :refund_completed
      ]
    )

    field(:inserted_at, :utc_datetime_usec)
  end
end

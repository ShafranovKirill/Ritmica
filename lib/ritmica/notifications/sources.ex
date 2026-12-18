defmodule Ritmica.Notifications.Sources.Booking do
  @moduledoc "Read-only fields for notification delivery in the current organization."
  use Ecto.Schema

  schema "bookings" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:customer_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:terms, :map)
    field(:editor_fields, :map, redact: true)
    field(:status, Ecto.Enum, values: [:confirmed, :cancelled, :completed, :no_show])
  end
end

defmodule Ritmica.Notifications.Sources.Event do
  @moduledoc "Read-only fields for notification delivery in the current organization."
  use Ecto.Schema

  schema "booking_events" do
    field(:organization_id, :id)
    field(:booking_id, :id)
    field(:related_booking_id, :id)
    field(:refund_id, :id)
    field(:refund_amount_minor, :integer)
    field(:change, :map, redact: true)
    field(:inserted_at, :utc_datetime_usec)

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
  end
end

defmodule Ritmica.Notifications.Sources.Customer do
  @moduledoc "Read-only fields for notification delivery in the current organization."
  use Ecto.Schema

  schema "customers" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:person_id, :id)
    field(:phone, :string, redact: true)
  end
end

defmodule Ritmica.Notifications.Sources.Branch do
  @moduledoc "Read-only fields for notification delivery in the current organization."
  use Ecto.Schema

  schema "branches" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:address, :string)
    field(:time_zone, :string)
  end
end

defmodule Ritmica.Notifications.Sources.Organization do
  @moduledoc "Read-only fields for notification delivery in the current organization."
  use Ecto.Schema
  @schema_prefix "public"
  schema "organizations" do
    field(:name, :string)
  end
end

defmodule Ritmica.Notifications.Sources.Refund do
  @moduledoc "Read-only fields for notification delivery in the current organization."
  use Ecto.Schema

  schema "payment_refunds" do
    field(:attempt_id, :id)
    field(:organization_id, :id)
  end
end

defmodule Ritmica.Notifications.Sources.Attempt do
  @moduledoc "Read-only fields for notification delivery in the current organization."
  use Ecto.Schema

  schema "payment_attempts" do
    field(:currency, :string)
    field(:organization_id, :id)
  end
end

defmodule Ritmica.Notifications.Sources.Consent do
  @moduledoc "Read-only fields for notification delivery in the current organization."
  use Ecto.Schema

  schema "customer_consents" do
    field(:organization_id, :id)
    field(:customer_id, :id)
    field(:purpose, :string)
    field(:granted, :boolean)
  end
end

defmodule Ritmica.Identity.Sources.Booking do
  @moduledoc "Read-only fields for Identity.Sources queries."
  use Ecto.Schema

  schema "bookings" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:session_id, :id)
    field(:status, Ecto.Enum, values: [:confirmed, :cancelled, :completed, :no_show])
  end
end

defmodule Ritmica.Identity.Sources.Session do
  @moduledoc "Read-only fields for Identity.Sources queries."
  use Ecto.Schema

  schema "class_sessions" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:cancelled_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Identity.Sources.BookingReservations do
  @moduledoc "Read-only fields for Identity.Sources queries."
  use Ecto.Schema

  schema "booking_reservations" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:cancelled_at, :utc_datetime_usec)
    field(:converted_booking_id, :id)
  end
end

defmodule Ritmica.Identity.Sources.Branch do
  @moduledoc "Read-only fields for Identity.Sources queries."
  use Ecto.Schema

  schema "branches" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:time_zone, :string)
  end
end

defmodule Ritmica.Identity.Sources.Company do
  @moduledoc "Read-only fields for Identity.Sources queries."
  use Ecto.Schema
  @schema_prefix "public"
  schema "organizations" do
    field(:slug, :string)
  end
end

defmodule Ritmica.Identity.Sources.InviteDelivery do
  @moduledoc "Read-only fields for Identity.Sources queries."
  use Ecto.Schema

  schema "notification_deliveries" do
    field(:system_purpose, :string)
    field(:system_key, :string)
    field(:email_recipient, :string)
    field(:status, :string)
  end
end

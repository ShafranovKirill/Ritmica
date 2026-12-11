defmodule Ritmica.Payments.Store do
  @moduledoc false
  use Ecto.Schema

  schema "payment_stores" do
    field(:webhook_token, Ecto.UUID, redact: true)
    field(:organization_id, :id)
    field(:provider, :string)
    field(:account_ref, :string)
    field(:encrypted_key, :binary, redact: true)
    field(:secret_ref, :string, redact: true)
    field(:mode, Ecto.Enum, values: [:test, :live])
    field(:active, :boolean)
    field(:receipt_settings, :map)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.Policy do
  @moduledoc false
  use Ecto.Schema

  schema "payment_policies" do
    field(:organization_id, :id)
    field(:service_id, :id)
    field(:store_id, :id)
    field(:late_refund_percent, :integer)
    field(:no_show_refund_percent, :integer)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.Attempt do
  @moduledoc false
  use Ecto.Schema

  schema "payment_attempts" do
    field(:dispatched_at, :utc_datetime_usec)
    field(:organization_id, :id)
    field(:store_id, :id)
    field(:customer_id, :id)
    field(:actor_id, :id)
    field(:reference, Ecto.UUID)
    field(:status, Ecto.Enum, values: [:pending, :succeeded, :canceled, :review])
    field(:kind, Ecto.Enum, values: [:reserve, :link, :cash, :package])
    field(:amount_minor, :integer)
    field(:currency, :string)
    field(:external_id, :string)
    field(:checkout_url, :string, redact: true)
    field(:expires_at, :utc_datetime_usec)
    field(:release_at, :utc_datetime_usec)
    field(:released_at, :utc_datetime_usec)
    field(:return_url, :string)
    field(:package_terms, :map)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.Share do
  @moduledoc false
  use Ecto.Schema

  schema "payment_shares" do
    field(:organization_id, :id)
    field(:attempt_id, :id)
    field(:booking_id, :id)
    field(:amount_minor, :integer)
    field(:policy, :map)
    field(:active, :boolean)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.Refund do
  @moduledoc false
  use Ecto.Schema

  schema "payment_refunds" do
    field(:dispatched_at, :utc_datetime_usec)
    field(:organization_id, :id)
    field(:attempt_id, :id)
    field(:share_id, :id)
    field(:actor_id, :id)
    field(:reference, Ecto.UUID)
    field(:status, Ecto.Enum, values: [:pending, :succeeded, :canceled, :review])
    field(:amount_minor, :integer)
    field(:external_id, :string)
    field(:operation, :string)
    field(:reason, :string)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.Decision do
  @moduledoc false
  use Ecto.Schema

  schema "payment_decisions" do
    field(:organization_id, :id)
    field(:share_id, :id)
    field(:booking_id, :id)
    field(:actor_id, :id)
    field(:initiative, Ecto.Enum, values: [:studio, :customer, :no_show])
    field(:status, Ecto.Enum, values: [:automatic, :review, :approved, :superseded])
    field(:suggested_minor, :integer)
    field(:approved_minor, :integer)
    field(:reason, :string)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.Receipt do
  @moduledoc false
  use Ecto.Schema

  schema "payment_receipts" do
    field(:dispatched_at, :utc_datetime_usec)
    field(:organization_id, :id)
    field(:attempt_id, :id)
    field(:refund_id, :id)
    field(:share_id, :id)
    field(:reference, Ecto.UUID)
    field(:kind, Ecto.Enum, values: [:advance, :settlement, :refund])
    field(:status, Ecto.Enum, values: [:pending, :succeeded, :canceled, :review])
    field(:external_id, :string)
    field(:amount_minor, :integer)
    field(:payload, :map, redact: true)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.CashEntry do
  @moduledoc false
  use Ecto.Schema

  schema "cash_entries" do
    field(:organization_id, :id)
    field(:attempt_id, :id)
    field(:refund_id, :id)
    field(:actor_id, :id)
    field(:kind, Ecto.Enum, values: [:charge, :refund])
    field(:amount_minor, :integer)
    field(:currency, :string)
    field(:reference, Ecto.UUID)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.Inbox do
  @moduledoc false
  use Ecto.Schema

  @schema_prefix "public"
  schema "payment_inbox" do
    field(:organization_id, :id)
    field(:store_id, :id)
    field(:kind, Ecto.Enum, values: [:payment, :refund])
    field(:external_id, :string)
    field(:event, :string)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.Route do
  @moduledoc false
  use Ecto.Schema

  @schema_prefix "platform"
  @primary_key {:reference, Ecto.UUID, autogenerate: false}
  schema "payment_routes" do
    field(:organization_id, :id)
    field(:attempt_id, :id)
    field(:store_id, :id)
  end
end

defmodule Ritmica.Payments.Pass do
  @moduledoc false
  use Ecto.Schema

  schema "visit_passes" do
    field(:benefit_type_id, :id, load_in_query: false)
    field(:branch_ids, {:array, :id})
    field(:organization_id, :id)
    field(:customer_id, :id)
    field(:actor_id, :id)
    field(:attempt_id, :id)
    field(:renewed_from_id, :id)
    field(:service_id, :id)
    field(:total, :integer)
    field(:available, :integer)
    field(:expires_at, :utc_datetime_usec)
    field(:late_restore, :boolean)
    field(:no_show_restore, :boolean)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.Visit do
  @moduledoc false
  use Ecto.Schema

  schema "pass_visits" do
    field(:organization_id, :id)
    field(:pass_id, :id)
    field(:booking_id, :id)
    field(:status, Ecto.Enum, values: [:reserved, :spent, :restored])
    field(:policy, :map)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.PassEntry do
  @moduledoc false
  use Ecto.Schema

  schema "pass_entries" do
    field(:organization_id, :id)
    field(:pass_id, :id)
    field(:booking_id, :id)
    field(:actor_id, :id)
    field(:operation, :string)
    field(:delta, :integer)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.Certificate do
  @moduledoc false
  use Ecto.Schema

  schema "gift_certificates" do
    field(:organization_id, :id)
    field(:customer_id, :id)
    field(:actor_id, :id)
    field(:account_branch_id, :id)
    field(:nominal_minor, :integer)
    field(:available_minor, :integer)
    field(:currency, :string)
    field(:policy, :map)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.CertificateEntry do
  @moduledoc false
  use Ecto.Schema

  schema "certificate_entries" do
    field(:organization_id, :id)
    field(:certificate_id, :id)
    field(:booking_id, :id)
    field(:actor_id, :id)
    field(:operation, :string)
    field(:delta_minor, :integer)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.ShiftCancellation do
  @moduledoc false
  use Ecto.Schema

  schema "shift_cancellations" do
    field(:session_id, :id)
    field(:reason, :string, redact: true)
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:actor_id, :id)
    field(:day, :date)
    field(:digest, :string)
    field(:summary, :map)
    field(:status, Ecto.Enum, values: [:preview, :running, :done])
    field(:expires_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Payments.ShiftItem do
  @moduledoc false
  use Ecto.Schema

  schema "shift_cancellation_items" do
    field(:organization_id, :id)
    field(:cancellation_id, :id)
    field(:session_id, :id)
    field(:booking_id, :id)
    field(:status, Ecto.Enum, values: [:pending, :done])
    timestamps(type: :utc_datetime_usec)
  end
end

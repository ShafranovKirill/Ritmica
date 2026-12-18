defmodule Ritmica.Registries.Sources.Audit do
  @moduledoc "Read-only fields for the authorized operations registry."
  use Ecto.Schema

  schema "audit_events" do
    field(:organization_id, :id)
    field(:actor_id, :id)
    field(:action, :string)
    field(:subject_id, :id)
    field(:inserted_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Registries.Sources.DataExchange do
  @moduledoc "Read-only fields for the authorized operations registry."
  use Ecto.Schema

  schema "data_exchange_files" do
    field(:organization_id, :id)
    field(:actor_id, :id)
    field(:branch_id, :id)
    field(:inserted_at, :utc_datetime_usec)
    field(:kind, Ecto.Enum, values: [:customers, :bookings])
    field(:operation, Ecto.Enum, values: [:import, :export])
  end
end

defmodule Ritmica.Registries.Sources.Delivery do
  @moduledoc "Read-only fields for the authorized operations registry."
  use Ecto.Schema

  schema "notification_deliveries" do
    field(:rule_id, :id)
    field(:event_id, :id)
    field(:email_recipient, :string)
    field(:due_at, :utc_datetime_usec)
    field(:updated_at, :utc_datetime_usec)

    field(:status, Ecto.Enum,
      values: [:pending, :sending, :accepted, :delivered, :skipped, :failed, :unknown]
    )
  end
end

defmodule Ritmica.Registries.Sources.Rule do
  @moduledoc "Read-only fields for the authorized operations registry."
  use Ecto.Schema

  schema "notification_rules" do
    field(:organization_id, :id)

    field(:event, Ecto.Enum,
      values: [
        :campaign,
        :confirmed,
        :reminder,
        :repeat_visit,
        :rescheduled,
        :cancelled,
        :refund_started,
        :refund_completed
      ]
    )

    field(:channel, Ecto.Enum, values: [:sms, :push, :email])
  end
end

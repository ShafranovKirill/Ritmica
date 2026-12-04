defmodule Ritmica.Notifications.Rule do
  @moduledoc false
  use Ecto.Schema

  schema "notification_rules" do
    field(:organization_id, :id)

    field(:event, Ecto.Enum,
      values: [
        :campaign,
        :confirmed,
        :reminder,
        :rescheduled,
        :cancelled,
        :refund_started,
        :refund_completed
      ]
    )

    field(:channel, Ecto.Enum, values: [:sms, :push])
    field(:enabled, :boolean)
    field(:lead_minutes, :integer)
  end
end

defmodule Ritmica.Notifications.Delivery do
  @moduledoc false
  use Ecto.Schema

  schema "notification_deliveries" do
    field(:rule_id, :id)
    field(:event_id, :id)

    field(:status, Ecto.Enum,
      values: [:pending, :sending, :accepted, :delivered, :skipped, :failed, :unknown]
    )

    field(:provider_id, :string)
    field(:due_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec)
  end
end

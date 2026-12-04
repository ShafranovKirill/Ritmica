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

    field(:channel, Ecto.Enum, values: [:sms, :push, :email])
    field(:enabled, :boolean)
    field(:lead_minutes, :integer)
  end

  def due_at(%__MODULE__{event: :reminder, lead_minutes: minutes}, booking, _),
    do: DateTime.add(booking.starts_at, -minutes, :minute)

  def due_at(_, _, event_time), do: event_time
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
    field(:email_recipient, :string)
    field(:recipient_hint, :string)
    field(:email_attempts, :integer, default: 0)
    field(:email_result, :string)
    field(:recipient_version, :string)
    field(:email_template_version, :string)
    field(:due_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec)
  end
end

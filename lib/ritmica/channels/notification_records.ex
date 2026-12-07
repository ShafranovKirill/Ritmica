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
        :repeat_visit,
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

  def enabled_for_visit?(%__MODULE__{event: :confirmed}, %{
        editor_fields: %{"confirmation" => false}
      }),
      do: false

  def enabled_for_visit?(%__MODULE__{event: :reminder, channel: channel}, booking),
    do: reminder_hours(booking, channel) != 0

  def enabled_for_visit?(_, _), do: true

  defp reminder_hours(booking, channel) do
    field = if channel == :email, do: "email_reminder_hours", else: "other_reminder_hours"
    get_in(Map.get(booking, :editor_fields, %{}), [field])
  end

  def due_at(%__MODULE__{event: :reminder, channel: channel, lead_minutes: minutes}, booking, _) do
    hours = reminder_hours(booking, channel)
    lead_minutes = if is_integer(hours), do: hours * 60, else: minutes
    DateTime.add(booking.starts_at, -lead_minutes, :minute)
  end

  def due_at(%__MODULE__{event: :repeat_visit}, booking, _) do
    {count, unit} = Integer.parse(booking.terms["reminder_interval"])
    at = DateTime.shift_zone!(booking.ends_at, booking.terms["policy"]["time_zone"] || "Etc/UTC")

    amount =
      case unit do
        "d" -> [day: count]
        "w" -> [week: count]
        "m" -> [month: count]
      end

    at |> DateTime.shift(amount) |> DateTime.shift_zone!("Etc/UTC")
  end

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

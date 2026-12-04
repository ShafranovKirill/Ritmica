defmodule Ritmica.Notifications.DeliveryIntent do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{EmailContacts, Repo}
  alias Ritmica.Notifications.{Delivery, Rule, Worker}
  alias Ritmica.Scheduling.{Booking, Event}

  @doc false
  def record(%Event{} = event, booking) do
    with :ok <- cancel_pending_reminders(event),
         {:ok, _} <- enqueue_all(event, booking) do
      {:ok, event}
    end
  end

  defp cancel_pending_reminders(%Event{kind: kind, booking_id: booking_id})
       when kind in [:cancelled, :no_show, :completed, :rescheduled] do
    Repo.update_all(
      from(d in Delivery,
        join: r in Rule,
        on: d.rule_id == r.id,
        join: e in Event,
        on: d.event_id == e.id,
        where:
          ((e.booking_id == ^booking_id and e.kind == :confirmed) or
             (e.related_booking_id == ^booking_id and e.kind == :rescheduled)) and
            r.event == :reminder and d.status == :pending
      ),
      set: [status: :skipped, updated_at: DateTime.utc_now()]
    )

    :ok
  end

  defp cancel_pending_reminders(_), do: :ok

  defp enqueue_all(event, booking) do
    {events, target} =
      case event do
        %Event{kind: :confirmed, related_booking_id: nil} ->
          {[:confirmed, :reminder], booking}

        %Event{kind: :rescheduled, related_booking_id: id} ->
          {[:rescheduled, :reminder], Repo.get!(Booking, id)}

        %Event{kind: :cancelled} ->
          {[:cancelled], booking}

        %Event{kind: kind} when kind in [:refund_started, :refund_completed] ->
          {[kind], booking}

        _ ->
          {[], booking}
      end

    rules =
      Repo.all(
        from(r in Rule,
          where: r.organization_id == ^event.organization_id and r.enabled and r.event in ^events
        )
      )

    Enum.reduce_while(rules, {:ok, nil}, fn rule, _ ->
      case enqueue(rule, event, target) do
        {:ok, _} = ok -> {:cont, ok}
        error -> {:halt, error}
      end
    end)
  end

  defp enqueue(rule, event, target) do
    due_at = Rule.due_at(rule, target, event.inserted_at)
    recipient = if rule.channel == :email, do: EmailContacts.for_booking(target)

    with {:ok, delivery} <-
           Repo.insert(%Delivery{
             rule_id: rule.id,
             event_id: event.id,
             status: :pending,
             due_at: due_at,
             email_recipient: recipient && Ritmica.Mail.mask(recipient.address),
             recipient_version: recipient && recipient.version,
             email_template_version: if(rule.channel == :email, do: "visit-ru-v1")
           }) do
      %{delivery_id: delivery.id}
      |> Worker.new(scheduled_at: due_at)
      |> Oban.insert()
    end
  end
end

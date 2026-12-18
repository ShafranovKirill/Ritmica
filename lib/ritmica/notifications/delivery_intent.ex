defmodule Ritmica.Notifications.DeliveryIntent do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{OrganizationJobs, Repo}
  alias Ritmica.Notifications.{Delivery, Rule, Worker}
  alias Ritmica.Notifications.Sources.{Booking, Event}

  @doc false
  def record(
        %{id: _, organization_id: org, kind: _, booking_id: _} = event,
        %{organization_id: org} = booking
      ) do
    with :ok <- cancel_pending_reminders(event),
         {:ok, _} <- enqueue_all(event, booking) do
      {:ok, event}
    end
  end

  def refresh_reminders(previous, booking) do
    keys = ~w(email_reminder_hours other_reminder_hours)

    if Map.take(previous.editor_fields, keys) != Map.take(booking.editor_fields, keys) do
      from(d in Delivery,
        join: r in Rule,
        on: r.id == d.rule_id,
        join: e in Event,
        on: e.id == d.event_id,
        where:
          r.enabled and d.status in [:pending, :skipped] and r.event == :reminder and
            ((e.kind == :confirmed and e.booking_id == ^booking.id) or
               (e.kind == :rescheduled and e.related_booking_id == ^booking.id)),
        select: {d, r, e},
        lock: fragment("FOR UPDATE OF ?", d)
      )
      |> Repo.all()
      |> Enum.each(fn {delivery, rule, event} ->
        due_at = Rule.due_at(rule, booking, event.inserted_at)

        enabled = Rule.enabled_for_visit?(rule, booking)

        cond do
          not enabled and delivery.status == :pending ->
            Repo.update!(Ecto.Changeset.change(delivery, status: :skipped))

          enabled and
              ((delivery.status == :pending and DateTime.compare(due_at, delivery.due_at) != :eq) or
                 (delivery.status == :skipped and not Rule.enabled_for_visit?(rule, previous))) ->
            Repo.update!(Ecto.Changeset.change(delivery, status: :pending, due_at: due_at))

            booking.organization_id
            |> OrganizationJobs.args(:delivery_id, delivery.id)
            |> Worker.new(scheduled_at: due_at)
            |> Oban.insert!()

          true ->
            :ok
        end
      end)
    end

    :ok
  end

  defp cancel_pending_reminders(%{kind: kind, booking_id: booking_id})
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
        %{kind: :confirmed, related_booking_id: nil} ->
          {[:confirmed, :reminder], booking}

        %{kind: :rescheduled, related_booking_id: id} ->
          {[:rescheduled, :reminder],
           Repo.get_by!(Booking, id: id, organization_id: event.organization_id)}

        %{kind: :completed} ->
          {if(booking.terms["reminder_interval"], do: [:repeat_visit], else: []), booking}

        %{kind: :cancelled} ->
          {[:cancelled], booking}

        %{kind: kind} when kind in [:refund_started, :refund_completed] ->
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
    enabled = Rule.enabled_for_visit?(rule, target)
    recipient = if rule.channel == :email, do: Ritmica.Mail.Recipient.for_booking(target)

    with {:ok, delivery} <-
           Repo.insert(%Delivery{
             rule_id: rule.id,
             event_id: event.id,
             status: if(enabled, do: :pending, else: :skipped),
             due_at: due_at,
             email_recipient: recipient && Ritmica.Mail.mask(recipient.address),
             recipient_version: recipient && recipient.version,
             email_template_version: if(rule.channel == :email, do: "visit-ru-v1")
           }) do
      if enabled do
        event.organization_id
        |> OrganizationJobs.args(:delivery_id, delivery.id)
        |> Worker.new(scheduled_at: due_at)
        |> Oban.insert()
      else
        {:ok, delivery}
      end
    end
  end
end

defmodule Ritmica.Notifications do
  @moduledoc "Transactional delivery intent and retry-safe processing of booking notifications."
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Audit, Repo}
  alias Ritmica.Channels.SMSAero
  alias Ritmica.Customers.Customer
  alias Ritmica.Notifications.{Delivery, Rule}
  alias Ritmica.Identity.Membership
  alias Ritmica.Organizations.Branch
  alias Ritmica.Scheduling.{Booking, Event}

  @events [
    :campaign,
    :confirmed,
    :reminder,
    :rescheduled,
    :cancelled,
    :refund_started,
    :refund_completed
  ]
  @channels [:push, :sms]

  @callback send(atom(), map()) ::
              :unavailable
              | {:delivered, String.t()}
              | {:accepted, String.t()}
              | {:unknown, String.t() | nil}
              | :failed
  @callback status(atom(), integer(), String.t()) :: :delivered | :failed | :unknown

  def delegate(actor, org, admin, enabled) when is_integer(admin) and is_boolean(enabled) do
    Access.run_locked(actor, org, :manage, "FOR NO KEY UPDATE", fn _ ->
      with {:ok, membership} <-
             Access.found(
               Repo.one(
                 from(m in Membership,
                   where:
                     m.organization_id == ^org and m.account_id == ^admin and
                       m.role == :admin and is_nil(m.revoked_at)
                 )
               )
             ),
           {:ok, membership} <- Repo.update(change(membership, manage_notifications: enabled)),
           {:ok, _} <-
             Audit.record(actor, org, "notification_rules.permission_changed", membership.id) do
        {:ok, membership}
      end
    end)
  end

  def configure(actor, org, event, channel, enabled, lead_minutes \\ 1440)
      when event in @events and channel in @channels and is_boolean(enabled) and
             is_integer(lead_minutes) and lead_minutes in 0..43_200 do
    manage(
      actor,
      org,
      fn ->
        changes = [enabled: enabled, lead_minutes: lead_minutes]

        with {:ok, rule} <-
               Repo.insert(
                 struct!(Rule, [organization_id: org, event: event, channel: channel] ++ changes),
                 on_conflict: [set: changes],
                 conflict_target: [:organization_id, :event, :channel],
                 returning: true
               ),
             {:ok, _} <- Audit.record(actor, org, "notification_rule.saved", rule.id) do
          {:ok, rule}
        end
      end,
      event
    )
  end

  def list_rules(actor, org) do
    manage(actor, org, fn ->
      {:ok,
       Repo.all(from(r in Rule, where: r.organization_id == ^org, order_by: [r.event, r.channel]))}
    end)
  end

  def list_deliveries(actor, org) do
    manage(actor, org, fn ->
      {:ok,
       Repo.all(
         from(d in Delivery,
           join: r in Rule,
           on: d.rule_id == r.id,
           where: r.organization_id == ^org,
           order_by: [desc: d.id],
           limit: 100
         )
       )}
    end)
  end

  defp manage(actor, org, fun, event \\ nil) do
    allowed = fn member ->
      if member.role == :owner or (member.role == :admin and member.manage_notifications),
        do: fun.(),
        else: {:error, :forbidden}
    end

    if event == :campaign,
      do: Access.run_in_block(actor, org, :member, :crm, allowed),
      else: Access.run(actor, org, :member, allowed)
  end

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
    due_at = due_at(rule, target, event.inserted_at)

    with {:ok, delivery} <-
           Repo.insert(%Delivery{
             rule_id: rule.id,
             event_id: event.id,
             status: :pending,
             due_at: due_at
           }) do
      %{delivery_id: delivery.id}
      |> Ritmica.Notifications.Worker.new(scheduled_at: due_at)
      |> Oban.insert()
    end
  end

  defp due_at(%Rule{event: :reminder, lead_minutes: minutes}, booking, _),
    do: DateTime.add(booking.starts_at, -minutes, :minute)

  defp due_at(_, _, event_time), do: event_time

  @doc false
  def process(id) do
    case Repo.transact(fn ->
           with {:ok, data} <- lock_delivery(id), do: claim(data)
         end) do
      {:ok, :send} -> deliver(id)
      {:ok, :reconcile} -> reconcile(id)
      {:ok, result} -> result
      {:error, :not_found} -> :ok
      {:error, _} -> {:error, :delivery_processing_failed}
    end
  end

  defp lock_delivery(id) do
    query =
      from(d in Delivery,
        join: r in Rule,
        on: d.rule_id == r.id,
        join: e in Event,
        on: d.event_id == e.id and r.organization_id == e.organization_id,
        where: d.id == ^id,
        select: {d, r, e}
      )

    with {:ok, {_, rule, event}} <- Access.found(Repo.one(query)),
         booking_id =
           if(event.kind == :rescheduled, do: event.related_booking_id, else: event.booking_id),
         {:ok, booking} <-
           Access.found(
             Repo.one(
               from(b in Booking,
                 where: b.organization_id == ^event.organization_id and b.id == ^booking_id,
                 lock: "FOR SHARE"
               )
             )
           ),
         {:ok, delivery} <-
           Access.found(
             Repo.one(from(d in Delivery, where: d.id == ^id, lock: "FOR NO KEY UPDATE"))
           ),
         {:ok, rule} <-
           Access.found(Repo.one(from(r in Rule, where: r.id == ^rule.id, lock: "FOR SHARE"))) do
      {:ok, {delivery, rule, event, booking}}
    end
  end

  defp claim({%Delivery{status: :pending} = d, rule, event, booking} = data) do
    now = DateTime.utc_now()
    delay = DateTime.diff(due_at(rule, booking, event.inserted_at), now, :second)

    cond do
      not current?(rule, booking, now) ->
        save(d, :skipped, nil, :ok)

      delay > 0 ->
        {:ok, {:snooze, delay}}

      true ->
        case preceding_push(data) do
          :wait -> {:ok, {:snooze, 30}}
          :handled -> save(d, :skipped, nil, :ok)
          :proceed -> save(d, :sending, nil, :send)
        end
    end
  end

  defp claim({%Delivery{status: :sending} = d, _, _, _}) do
    if DateTime.diff(DateTime.utc_now(), d.updated_at) >= 30,
      do: save(d, :unknown, nil, :ok),
      else: {:ok, {:snooze, 30}}
  end

  defp claim({%Delivery{status: :accepted}, _, _, _}), do: {:ok, :reconcile}
  defp claim(_), do: {:ok, :ok}

  defp deliver(id) do
    Repo.transact(fn ->
      with {:ok, {%Delivery{status: :sending} = d, rule, _, booking}} <- lock_delivery(id) do
        customer =
          Repo.get_by!(Customer,
            id: booking.customer_id,
            organization_id: booking.organization_id
          )

        branch =
          Repo.get_by!(Branch, id: booking.branch_id, organization_id: booking.organization_id)

        message = %{
          key: "ritmica-delivery-#{d.id}",
          organization_id: booking.organization_id,
          phone: customer.phone,
          account_id: customer.account_id,
          event: rule.event,
          starts_at: DateTime.shift_zone!(booking.starts_at, branch.time_zone),
          service: booking.terms["service_name"]
        }

        if current?(rule, booking, DateTime.utc_now()) do
          case dispatch(rule.channel, message) do
            {:delivered, provider_id} -> save(d, :delivered, provider_id, :ok)
            {:accepted, provider_id} -> save(d, :accepted, provider_id, {:snooze, 60})
            {:unknown, provider_id} -> save(d, :unknown, provider_id, :ok)
            :unavailable -> save(d, :skipped, nil, :ok)
            :failed -> save(d, :failed, nil, :ok)
          end
        else
          save(d, :skipped, nil, :ok)
        end
      else
        {:ok, _} -> {:ok, :ok}
        error -> error
      end
    end)
    |> result()
  end

  defp reconcile(id) do
    Repo.transact(fn ->
      with {:ok, {%Delivery{status: :accepted} = d, rule, _, _}} <- lock_delivery(id) do
        case delivery_status(rule.channel, rule.organization_id, d.provider_id) do
          :delivered ->
            save(d, :delivered, d.provider_id, :ok)

          :failed ->
            save(d, :failed, d.provider_id, :ok)

          :unknown ->
            if DateTime.diff(DateTime.utc_now(), d.updated_at, :hour) < 24,
              do: {:ok, {:snooze, 300}},
              else: save(d, :unknown, d.provider_id, :ok)
        end
      else
        {:ok, _} -> {:ok, :ok}
        error -> error
      end
    end)
    |> result()
  end

  defp current?(%Rule{enabled: false}, _, _), do: false

  defp current?(%Rule{event: kind}, _, _) when kind in [:refund_started, :refund_completed],
    do: true

  defp current?(%Rule{event: :cancelled}, booking, _), do: booking.status == :cancelled

  defp current?(%Rule{event: :reminder}, booking, now),
    do: booking.status == :confirmed and DateTime.compare(booking.starts_at, now) == :gt

  defp current?(_, booking, _), do: booking.status == :confirmed

  defp preceding_push({_, %Rule{channel: :sms} = rule, event, _}) do
    query =
      from(d in Delivery,
        join: r in Rule,
        on: d.rule_id == r.id,
        where:
          d.event_id == ^event.id and r.event == ^rule.event and r.channel == :push and r.enabled,
        select: d.status
      )

    case Repo.one(query) do
      status when status in [:pending, :sending] -> :wait
      status when status in [:accepted, :delivered, :unknown] -> :handled
      _ -> :proceed
    end
  end

  defp preceding_push(_), do: :proceed

  defp save(delivery, status, provider_id, result) do
    with {:ok, _} <- Repo.update(change(delivery, status: status, provider_id: provider_id)),
         do: {:ok, result}
  end

  defp result({:ok, result}), do: result
  defp result({:error, _}), do: {:error, :delivery_processing_failed}

  @doc false
  def dispatch(channel, message), do: adapter().send(channel, message)

  @doc false
  def delivery_status(channel, org, id), do: adapter().status(channel, org, id)

  defp adapter, do: Application.get_env(:ritmica, :notification_adapter, __MODULE__)

  @doc false
  def send(:push, _), do: :unavailable

  def send(:sms, %{organization_id: org, phone: phone} = message) when is_binary(phone) do
    case SMSAero.send(org, phone, sms_text(message)) do
      {:ok, id} -> {:accepted, id}
      {:error, :provider_not_configured} -> :unavailable
      {:error, :rejected} -> :failed
      {:error, _} -> {:unknown, nil}
    end
  end

  def send(:sms, _), do: :unavailable

  @doc false
  def status(:sms, org, id), do: SMSAero.status(org, id)
  def status(_, _, _), do: :unknown

  defp sms_text(%{event: :campaign, body: body}), do: body

  defp sms_text(message) do
    action =
      case message.event do
        :confirmed -> "Запись подтверждена"
        :reminder -> "Напоминание о визите"
        :rescheduled -> "Запись перенесена"
        :cancelled -> "Запись отменена"
        :refund_started -> "Возврат оплаты начат"
        :refund_completed -> "Возврат оплаты завершён"
      end

    "Ritmica. " <>
      action <>
      ". " <>
      (message.service || "") <>
      " " <>
      Calendar.strftime(message.starts_at, "%d.%m.%Y %H:%M")
  end

  defmodule Worker do
    use Oban.Worker, queue: :notifications

    @impl Oban.Worker
    def timeout(_job), do: :timer.seconds(15)

    @impl Oban.Worker
    def perform(%Oban.Job{args: %{"delivery_id" => id}}), do: Ritmica.Notifications.process(id)
  end
end

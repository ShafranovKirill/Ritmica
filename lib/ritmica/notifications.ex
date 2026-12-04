defmodule Ritmica.Notifications do
  @moduledoc "Transactional delivery intent and retry-safe processing of booking notifications."
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Audit, Repo}
  alias Ritmica.Channels.SMSAero
  alias Ritmica.EmailContacts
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
  @channels [:push, :sms, :email]

  @callback send(atom(), map()) ::
              :unavailable
              | {:delivered, String.t()}
              | {:accepted, String.t()}
              | {:unknown, String.t() | nil}
              | {:temporary, String.t() | nil}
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
    if channel == :email and event == :campaign do
      {:error, :invalid_channel}
    else
      configure_rule(actor, org, event, channel, enabled, lead_minutes)
    end
  end

  def configure_channels(actor, org, event, attrs, lead)
      when event in @events and event != :campaign and is_integer(lead) and lead in 0..43_200 do
    manage(
      actor,
      org,
      fn ->
        Enum.reduce_while(@channels, {:ok, :saved}, fn channel, acc ->
          enabled = Map.get(attrs, Atom.to_string(channel)) == "on"

          case configure(actor, org, event, channel, enabled, lead) do
            {:ok, _} -> {:cont, acc}
            error -> {:halt, error}
          end
        end)
      end,
      event
    )
  end

  defp configure_rule(actor, org, event, channel, enabled, lead_minutes) do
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

  def email_transport_status(actor, org) do
    manage(actor, org, fn -> {:ok, Ritmica.Mail.Postbox.configuration()} end)
  end

  def list_rules(actor, org) do
    manage(actor, org, fn ->
      {:ok,
       Repo.all(from(r in Rule, where: r.organization_id == ^org, order_by: [r.event, r.channel]))}
    end)
  end

  def list_deliveries(actor, org), do: deliveries(actor, org, %{}, :records)
  def delivery_overview(actor, org, filters), do: deliveries(actor, org, filters, :overview)

  defp deliveries(actor, org, filters, projection) do
    manage(actor, org, fn ->
      membership = Repo.get_by!(Membership, account_id: actor, organization_id: org)

      limit = Map.get(filters, :limit, 100)
      show_recipient? = Access.contacts?(membership)

      query =
        from(d in Delivery,
          join: r in Rule,
          on: d.rule_id == r.id,
          join: e in Event,
          on: d.event_id == e.id,
          join: b in Booking,
          on: b.id == fragment("COALESCE(?, ?)", e.related_booking_id, e.booking_id),
          where: r.organization_id == ^org,
          order_by: [desc: d.id],
          limit: ^limit
        )

      query =
        if membership.role == :owner do
          query
        else
          branches = Access.branches(membership) |> select([b], b.id)
          where(query, [d, r, e, b], b.branch_id in subquery(branches))
        end

      query =
        Enum.reduce(Map.delete(filters, :limit), query, fn
          {:branch, id}, q -> where(q, [d, r, e, b], b.branch_id == ^id)
          {:event, event}, q -> where(q, [d, r], r.event == ^event)
          {:channel, channel}, q -> where(q, [d, r], r.channel == ^channel)
          {:status, status}, q -> where(q, [d], d.status == ^status)
          {:before, id}, q -> where(q, [d], d.id < ^id)
          {:id, id}, q -> where(q, [d], d.id == ^id)
          {:from, from}, q -> where(q, [d], d.inserted_at >= ^from)
          {:until, until}, q -> where(q, [d], d.inserted_at < ^until)
        end)

      case projection do
        :records ->
          {:ok, Repo.all(query)}

        :overview ->
          {:ok,
           Repo.all(
             from([d, r, e, b] in query,
               select: %{
                 id: d.id,
                 booking_id: b.id,
                 event: r.event,
                 channel: r.channel,
                 status: d.status,
                 date: d.inserted_at,
                 reason: d.email_result,
                 recipient:
                   fragment(
                     "CASE WHEN ? THEN COALESCE(?, ?) END",
                     ^show_recipient?,
                     d.recipient_hint,
                     d.email_recipient
                   )
               }
             )
           )}
      end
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

  defp claim(
         {%Delivery{status: :pending, email_attempts: attempts} = d, rule, event, booking} = data
       ) do
    now = DateTime.utc_now()
    delay = DateTime.diff(due_at(rule, booking, event.inserted_at), now, :second)

    cond do
      rule.channel == :email and attempts >= 4 ->
        save(d, :failed, nil, :ok)

      not current?(rule, booking, now) ->
        save(d, :skipped, nil, :ok)

      delay > 0 ->
        {:ok, {:snooze, delay}}

      true ->
        case preceding_push(data) do
          :wait -> {:ok, {:snooze, 30}}
          :handled -> save(d, :skipped, nil, :ok)
          :proceed -> mark_sending(d, rule)
        end
    end
  end

  defp claim({%Delivery{status: :sending} = d, _, _, _}) do
    if DateTime.diff(DateTime.utc_now(), d.updated_at) >= 30,
      do: save(d, :unknown, nil, :ok),
      else: {:ok, {:snooze, 30}}
  end

  defp claim({%Delivery{status: :accepted}, %Rule{channel: :email}, _, _}), do: {:ok, :ok}
  defp claim({%Delivery{status: :accepted}, _, _, _}), do: {:ok, :reconcile}
  defp claim(_), do: {:ok, :ok}

  defp deliver(id) do
    case Repo.transact(fn -> deliver_transaction(id) end) do
      {:ok, {:send_email, delivery, message}} ->
        delivery.id
        |> then(&dispatch(:email, Map.put(message, :key, "ritmica-delivery-#{&1}")))
        |> then(&finalize_delivery(delivery.id, &1))

      {:ok, result} ->
        result

      {:error, _} ->
        {:error, :delivery_processing_failed}
    end
  end

  defp deliver_transaction(id) do
    with {:ok, {%Delivery{status: :sending} = delivery, rule, event, booking}} <-
           lock_delivery(id),
         {:ok, branch} <- branch_for(booking) do
      cond do
        not current?(rule, booking, DateTime.utc_now()) ->
          save(delivery, :skipped, nil, :ok)

        rule.channel == :email ->
          prepare_email(delivery, rule, event, booking, branch)

        true ->
          message = delivery_message(delivery, rule, event, booking, branch, nil)

          with {:ok, delivery} <- save_recipient_hint(delivery, rule.channel, message.phone) do
            dispatch(rule.channel, message) |> save_outcome(delivery)
          end
      end
    else
      error -> error
    end
  end

  defp save_recipient_hint(delivery, :sms, phone) when is_binary(phone),
    do: Repo.update(change(delivery, recipient_hint: "••••" <> String.slice(phone, -4, 4)))

  defp save_recipient_hint(delivery, _, _), do: {:ok, delivery}

  defp prepare_email(delivery, rule, event, booking, branch) do
    contact = EmailContacts.for_booking(booking)

    cond do
      is_nil(contact) or contact.version != delivery.recipient_version ->
        skip_email(delivery, "contact_missing_or_changed")

      event.kind == :refund_completed and is_nil(event.refund_amount_minor) ->
        skip_email(delivery, "refund_share_unverified")

      event.kind in [:refund_started, :refund_completed] and event.refund_amount_minor == 0 ->
        skip_email(delivery, "no_refund_on_share")

      true ->
        message = delivery_message(delivery, rule, event, booking, branch, contact.address)
        {:ok, {:send_email, delivery, message}}
    end
  end

  defp skip_email(delivery, reason) do
    with {:ok, _} <- Repo.update(change(delivery, status: :skipped, email_result: reason)),
         do: {:ok, :ok}
  end

  defp branch_for(booking) do
    Access.found(
      Repo.get_by(Branch,
        id: booking.branch_id,
        organization_id: booking.organization_id
      )
    )
  end

  defp save_outcome({:delivered, provider_id}, delivery),
    do: save(delivery, :delivered, provider_id, :ok)

  defp save_outcome({:accepted, provider_id}, delivery),
    do: save(delivery, :accepted, provider_id, {:snooze, 60})

  defp save_outcome({:unknown, provider_id}, delivery),
    do: save(delivery, :unknown, provider_id, :ok)

  defp save_outcome(:unavailable, delivery), do: save(delivery, :skipped, nil, :ok)
  defp save_outcome(:failed, delivery), do: save(delivery, :failed, nil, :ok)

  defp delivery_message(delivery, rule, event, booking, branch, address) do
    customer =
      Repo.get_by!(Customer, id: booking.customer_id, organization_id: booking.organization_id)

    starts_at = DateTime.shift_zone!(booking.starts_at, branch.time_zone)

    %{
      key: "ritmica-delivery-#{delivery.id}",
      organization_id: booking.organization_id,
      phone: customer.phone,
      account_id: customer.account_id,
      event: rule.event,
      starts_at: starts_at,
      refund_id: event.refund_id,
      refund_amount_minor: event.refund_amount_minor,
      old_booking_id: event.booking_id,
      service: booking.terms["service_name"],
      performer: booking.terms["performer_name"]
    }
    |> then(fn message ->
      if rule.channel == :email do
        Map.merge(message, email_content(message, address, booking, branch))
      else
        message
      end
    end)
  end

  defp email_content(message, address, booking, branch) do
    org = Repo.get!(Ritmica.Organizations.Organization, booking.organization_id)
    {subject, detail} = email_copy(message.event, org.name)
    when_text = view_time(message.starts_at, branch.time_zone)
    refund = refund_detail(message.refund_id, message.refund_amount_minor)

    timing =
      if message.event == :rescheduled do
        ["Стало: " <> when_text, previous_time(message)]
      else
        [when_text]
      end

    lines =
      timing ++
        [
          "#{org.name} · #{branch.name}",
          branch.address,
          message.service,
          message.performer,
          detail,
          refund
        ]

    lines = Enum.reject(lines, &(&1 in [nil, ""]))
    html = Enum.map_join(lines, "", &"<p>#{html_escape(&1)}</p>")
    %{to: address, subject: subject, text: Enum.join(lines, "\n"), html: html}
  end

  defp refund_detail(refund_id, amount) when is_integer(refund_id) and is_integer(amount) do
    case Repo.get(Ritmica.Payments.Refund, refund_id) do
      %Ritmica.Payments.Refund{attempt_id: attempt_id} ->
        case Repo.get(Ritmica.Payments.Attempt, attempt_id) do
          %Ritmica.Payments.Attempt{currency: "RUB"} ->
            %{"value" => value} = Ritmica.Payments.YooKassa.amount(amount, "RUB")
            "Сумма возврата: #{value} RUB"

          _ ->
            nil
        end

      _ ->
        nil
    end
  end

  defp refund_detail(_, _), do: nil

  defp previous_time(message) do
    with %Booking{organization_id: org} = old when org == message.organization_id <-
           Repo.get(Booking, message.old_booking_id),
         {:ok, branch} <- branch_for(old) do
      "Было: " <> view_time(old.starts_at, branch.time_zone)
    else
      _ -> nil
    end
  end

  defp view_time(time, zone) do
    local = DateTime.shift_zone!(time, zone)
    Calendar.strftime(local, "%d.%m.%Y %H:%M") <> " (#{zone})"
  end

  defp html_escape(value) do
    value
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end

  defp email_copy(:confirmed, org), do: {"Вы записаны в #{org}", "Ваша запись подтверждена."}

  defp email_copy(:reminder, org),
    do: {"Напоминание о визите в #{org}", "Напоминаем о предстоящем визите."}

  defp email_copy(:rescheduled, org),
    do: {"Ваша запись в #{org} перенесена", "Время вашей записи изменено."}

  defp email_copy(:cancelled, org),
    do: {"Ваша запись в #{org} отменена", "Ваша запись отменена."}

  defp email_copy(:refund_started, _),
    do: {"Возврат оплаты по вашей записи начат", "Оформлен возврат оплаты."}

  defp email_copy(:refund_completed, _),
    do: {"Возврат оплаты по вашей записи выполнен", "Провайдер подтвердил выполнение возврата."}

  defp finalize_delivery(id, outcome) do
    {status, provider_id, result} =
      case outcome do
        {:accepted, provider_id} -> {:accepted, provider_id, {:snooze, 60}}
        {:delivered, provider_id} -> {:delivered, provider_id, :ok}
        {:unknown, provider_id} -> {:unknown, provider_id, :ok}
        :temporary -> {:pending, nil, {:snooze, 60}}
        :unavailable -> {:failed, nil, :ok}
        :failed -> {:failed, nil, :ok}
      end

    {count, _} =
      Repo.update_all(
        from(d in Delivery, where: d.id == ^id and d.status == :sending),
        set: [
          status: status,
          provider_id: provider_id,
          email_result: Atom.to_string(status),
          updated_at: DateTime.utc_now()
        ]
      )

    if count == 1, do: result, else: :ok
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
    attrs = [status: status, provider_id: provider_id]

    attrs =
      if status in [:accepted, :delivered, :failed, :skipped],
        do: Keyword.put(attrs, :email_result, Atom.to_string(status)),
        else: attrs

    with {:ok, _} <- Repo.update(change(delivery, attrs)),
         do: {:ok, result}
  end

  defp mark_sending(delivery, %Rule{channel: :email}) do
    with {:ok, _} <-
           Repo.update(
             change(delivery, status: :sending, email_attempts: delivery.email_attempts + 1)
           ),
         do: {:ok, :send}
  end

  defp mark_sending(delivery, _rule), do: save(delivery, :sending, nil, :send)

  defp result({:ok, result}), do: result
  defp result({:error, _}), do: {:error, :delivery_processing_failed}

  @doc false
  def dispatch(:email, %{to: address, subject: subject, text: text, html: html, key: key}),
    do: Ritmica.Mail.deliver(key, address, subject, text, html)

  def dispatch(channel, message), do: adapter().send(channel, message)

  @doc false
  def campaign_channel_available?(org, channel) do
    case adapter() do
      __MODULE__ -> channel == :sms and SMSAero.configured?(org)
      custom -> Code.ensure_loaded?(custom) and function_exported?(custom, :send, 2)
    end
  end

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

  defp sms_text(%{event: event, body: body}) when event in [:campaign, :waitlist], do: body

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

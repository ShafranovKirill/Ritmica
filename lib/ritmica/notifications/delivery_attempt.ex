defmodule Ritmica.Notifications.DeliveryAttempt do
  @moduledoc false
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, OrganizationJobs, Repo}
  alias Ritmica.Notifications.Sources.{Attempt, Branch, Consent, Customer, Organization, Refund}
  alias Ritmica.Notifications.{Delivery, Rule}
  alias Ritmica.Notifications.Sources.{Booking, Event}
  import Ritmica.Notifications.Adapter, only: [dispatch: 2]

  def process(org, id) do
    case OrganizationJobs.transaction(org, fn ->
           with {:ok, data} <- lock_delivery(id), do: claim(data)
         end) do
      {:ok, :send} -> deliver(org, id)
      {:ok, :reconcile} -> reconcile(org, id)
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
      Ritmica.Delivery.Relations.rows([booking], :delivery_booking, {:delivery, id}, :booking)
      Ritmica.Delivery.Relations.rows([rule], :delivery_rule, {:delivery, id}, :notification_rule)
      Ritmica.Delivery.Relations.rows([event], :delivery_event, {:delivery, id}, :event)
      {:ok, {delivery, rule, event, booking}}
    end
  end

  defp claim(
         {%Delivery{status: :pending, email_attempts: attempts} = d, rule, event, booking} = data
       ) do
    now = DateTime.utc_now()
    delay = DateTime.diff(Rule.due_at(rule, booking, event.inserted_at), now, :second)

    cond do
      rule.channel == :email and attempts >= 4 ->
        save(d, :failed, nil, :ok)

      not Rule.enabled_for_visit?(rule, booking) or not current?(rule, booking, now) ->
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

  defp claim({%Delivery{status: :unknown, provider_id: id}, %Rule{channel: channel}, _, _})
       when is_binary(id) and channel != :email, do: {:ok, :reconcile}

  defp claim({%Delivery{status: :accepted}, _, _, _}), do: {:ok, :reconcile}
  defp claim(_), do: {:ok, :ok}

  defp deliver(org, id) do
    case OrganizationJobs.transaction(org, fn -> deliver_transaction(id) end) do
      {:ok, {:send_email, delivery, message}} ->
        key = Ritmica.Mail.delivery_key(delivery, org)
        outcome = dispatch(:email, Map.put(message, :key, key))

        OrganizationJobs.transaction(org, fn -> {:ok, finalize_delivery(delivery.id, outcome)} end)
        |> OrganizationJobs.result()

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
        not Rule.enabled_for_visit?(rule, booking) or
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
    contact = Ritmica.Mail.Recipient.for_booking(booking)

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

  defp save_outcome({:unknown, provider_id}, delivery) when is_binary(provider_id),
    do: save(delivery, :unknown, provider_id, {:snooze, 60})

  defp save_outcome({:unknown, provider_id}, delivery),
    do: save(delivery, :unknown, provider_id, :ok)

  # The provider may have accepted the request despite the transient error.
  defp save_outcome({:temporary, provider_id}, delivery),
    do: save_outcome({:unknown, provider_id}, delivery)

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
      account_id:
        customer.account_id ||
          Repo.get_by!(Customer, organization_id: booking.organization_id, id: customer.person_id).account_id,
      event: rule.event,
      starts_at: starts_at,
      refund_id: event.refund_id,
      refund_amount_minor: event.refund_amount_minor,
      old_booking_id: event.booking_id,
      previous_start: (event.change || %{})["previous_start"],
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
    org = Repo.get!(Organization, booking.organization_id)
    {subject, detail} = email_copy(message.event, org.name)
    when_text = view_time(message.starts_at, branch.time_zone)

    refund =
      refund_detail(booking.organization_id, message.refund_id, message.refund_amount_minor)

    timing =
      if message.event == :rescheduled do
        ["Стало: " <> when_text, previous_time(message)]
      else
        [when_text]
      end

    lines =
      timing ++
        [
          "#{org.name}, #{branch.name}",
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

  defp refund_detail(org, refund_id, amount) when is_integer(refund_id) and is_integer(amount) do
    rubles =
      from(r in Refund,
        join: a in Attempt,
        on: a.id == r.attempt_id and a.organization_id == r.organization_id,
        where: r.id == ^refund_id and r.organization_id == ^org and a.currency == "RUB"
      )

    if Repo.exists?(rubles) do
      kopecks = rem(amount, 100) |> Integer.to_string() |> String.pad_leading(2, "0")
      "Сумма возврата: #{div(amount, 100)}.#{kopecks} RUB"
    end
  end

  defp refund_detail(_, _, _), do: nil

  defp previous_time(%{previous_start: stamp, starts_at: %{time_zone: zone}})
       when is_binary(stamp) do
    {:ok, instant, _} = DateTime.from_iso8601(stamp)
    "Было: " <> view_time(instant, zone)
  end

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

  defp email_copy(:repeat_visit, org),
    do:
      {"Приглашение на повторный визит в #{org}",
       "Будем рады видеть вас снова. Вы можете выбрать удобное время для следующего визита."}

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

  defp reconcile(org, id) do
    OrganizationJobs.transaction(org, fn ->
      with {:ok, {%Delivery{status: status, provider_id: provider} = d, rule, _, _}}
           when status in [:accepted, :unknown] and is_binary(provider) <- lock_delivery(id) do
        Ritmica.Notifications.DeliveryStatus.check(d, rule, &save/4)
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

  defp current?(
         %Rule{event: kind, channel: channel},
         %{editor_fields: %{"confirmation" => _}} = booking,
         now
       )
       when kind in [:confirmed, :reminder] do
    consent =
      if channel == :email do
        not is_nil(Ritmica.Mail.Recipient.for_booking(booking))
      else
        consent_granted?(booking, "service_contact")
      end

    consent and booking.status == :confirmed and
      (kind != :reminder or DateTime.compare(booking.starts_at, now) == :gt)
  end

  defp current?(%Rule{event: :repeat_visit}, booking, _) do
    booking.status == :completed and consent_granted?(booking, "marketing")
  end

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

  defp consent_granted?(booking, purpose) do
    Repo.one(
      from(c in Consent,
        where:
          c.organization_id == ^booking.organization_id and c.customer_id == ^booking.customer_id and
            c.purpose == ^purpose,
        order_by: [desc: c.id],
        limit: 1,
        select: c.granted
      )
    ) == true
  end
end

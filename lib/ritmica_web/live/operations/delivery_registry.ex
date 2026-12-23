defmodule RitmicaWeb.OperationsLive.DeliveryRegistry do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  import RitmicaWeb.OperationsLive.RegistryFilters, only: [period: 1, time: 2]
  alias Ritmica.{Notifications, Waitlist}
  alias RitmicaWeb.OperationsNavigation

  defp localized_events(),
    do: [
      {:confirmed, gettext("Подтверждение")},
      {:reminder, gettext("Напоминание")},
      {:repeat_visit, gettext("Предложение повторного визита")},
      {:rescheduled, gettext("Перенос")},
      {:cancelled, gettext("Отмена")},
      {:refund_started, gettext("Возврат начат")},
      {:refund_completed, gettext("Возврат завершён")}
    ]

  defp localized_channels(), do: [push: "Push", sms: "SMS", email: gettext("Почта")]

  defp localized_states(),
    do: [
      pending: gettext("В очереди"),
      sending: gettext("Отправляется"),
      accepted: gettext("Принято провайдером"),
      delivered: gettext("Доставлено"),
      skipped: gettext("Пропущено"),
      failed: gettext("Ошибка"),
      unknown: gettext("Результат неизвестен")
    ]

  @page_size Ritmica.ListPage.size()

  embed_templates("delivery_registry.html")

  def settings(actor, org) do
    with {:ok, rules} <- Notifications.list_rules(actor, org.id),
         {:ok, transport} <- Notifications.transport_status(actor, org.id) do
      {:ok,
       %{
         rules: Map.new(rules, &{{&1.event, &1.channel}, &1}),
         events: events(org),
         email_transport: transport.email,
         sms?: transport.sms?
       }}
    end
  end

  defp events(org) do
    Enum.reject(localized_events(), fn {event, _} ->
      event in [:refund_started, :refund_completed] and :payments not in org.enabled_blocks
    end)
  end

  def load(actor, %{org: org, branch: branch}, params) do
    filters =
      period(params)
      |> Map.merge(%{
        branch: branch.id,
        channel: choice(params["channel"], localized_channels()),
        event:
          choice(
            params["event"],
            localized_events() ++ [waitlist: gettext("Приглашение из очереди")]
          ),
        status: choice(params["status"], localized_states()),
        limit: @page_size + 1
      })
      |> Map.reject(fn {_, value} -> is_nil(value) end)

    with {:ok, deliveries} <-
           page(:delivery, actor, org.id, branch.id, filters, params["before_delivery"]),
         {:ok, wait_sms} <-
           page(
             :wait,
             actor,
             org.id,
             branch.id,
             %{filters | limit: max(0, @page_size + 1 - length(deliveries))},
             params["before_wait"]
           ),
         {:ok, detail} <- detail(actor, org.id, branch.id, params["record"]) do
      {:ok,
       %{
         events: events(org),
         delivery: Enum.take(deliveries, @page_size),
         wait_sms: Enum.take(wait_sms, max(0, @page_size - length(deliveries))),
         delivery_next: next(deliveries, wait_sms, params["before_wait"]),
         delivery_detail: detail
       }}
    end
  end

  def save(actor, org, events, event, params) do
    with event when is_atom(event) and not is_nil(event) <- choice(event, events),
         {:ok, lead} <- lead_minutes(event, params) do
      Notifications.configure_channels(
        actor,
        org,
        event,
        Map.take(params, ~w(push sms email)),
        lead
      )
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_selection}
    end
  end

  defp page(_, _, _, _, %{limit: 0}, _), do: {:ok, []}
  defp page(_, _, _, _, _, "end"), do: {:ok, []}

  defp page(source, actor, org, branch, filters, cursor) do
    filters =
      case id(cursor) do
        nil -> filters
        before -> Map.put(filters, :before, before)
      end

    case source do
      :delivery ->
        if filters[:event] == :waitlist,
          do: {:ok, []},
          else: Notifications.delivery_overview(actor, org, filters)

      :wait ->
        if filters[:event] in [nil, :waitlist] and filters[:channel] in [nil, :sms],
          do: Waitlist.sms_deliveries(actor, org, branch, filters),
          else: {:ok, []}
    end
  end

  # Preserve the existing source order (notifications, then invitations).
  # The look-ahead row never advances the cursor of either source.
  defp next(deliveries, wait, before_wait) do
    left = @page_size - length(deliveries)

    cond do
      left < 0 ->
        %{
          "before_delivery" => Enum.at(deliveries, @page_size - 1).id,
          "before_wait" => before_wait || "start"
        }

      length(wait) <= left ->
        nil

      left == 0 ->
        %{"before_delivery" => "end", "before_wait" => before_wait || "start"}

      true ->
        %{"before_delivery" => "end", "before_wait" => Enum.at(wait, left - 1).id}
    end
  end

  defp detail(_, _, _, nil), do: {:ok, nil}

  defp detail(actor, org, branch, raw) do
    case String.split(raw, ":", parts: 2) do
      [kind, raw_id] when kind in ["delivery", "wait"] ->
        case id(raw_id) do
          nil ->
            {:ok, nil}

          id ->
            filters = %{id: id, limit: 1, branch: branch}

            result =
              if kind == "wait",
                do: Waitlist.sms_deliveries(actor, org, branch, filters),
                else: Notifications.delivery_overview(actor, org, filters)

            case result do
              {:ok, rows} -> {:ok, Enum.find_value(rows, &{kind, &1})}
              error -> error
            end
        end

      _ ->
        {:ok, nil}
    end
  end

  defp path(org, branch, params),
    do: OperationsNavigation.path(org, :notifications, branch, params)

  defp channels, do: localized_channels()
  defp states, do: localized_states()
  def event_label(:waitlist), do: gettext("Приглашение из очереди")
  def event_label(event), do: Keyword.get(localized_events(), event, to_string(event))

  defp rule_enabled(rules, event, channel, draft) do
    if draft["event"] == to_string(event),
      do: draft[to_string(channel)] == "on",
      else: match?(%{enabled: true}, rules[{event, channel}])
  end

  defp reminder_hours(rules, draft) do
    rule =
      Enum.find_value(localized_channels(), fn {channel, _} -> rules[{:reminder, channel}] end)

    draft["hours"] || if(rule, do: div(rule.lead_minutes, 60), else: 24)
  end

  def state(value) do
    Enum.find_value(localized_states(), fn {key, label} ->
      if to_string(key) == to_string(value), do: label
    end) ||
      case value do
        "unavailable" -> gettext("Окно или форма недоступны")
        "channel_unavailable" -> gettext("SMS-канал недоступен")
        "forbidden" -> gettext("Доступ отозван")
        "recipient_changed" -> gettext("Телефон клиента изменился")
        _ -> gettext("Состояние не определено")
      end
  end

  defp delivery_reason("consent_revoked"), do: gettext("Согласие отозвано")
  defp delivery_reason("no_verified_contact"), do: gettext("Нет подтверждённого контакта")
  defp delivery_reason(reason), do: reason

  defp lead_minutes(:reminder, %{"hours" => raw}) do
    case Integer.parse(if is_binary(raw), do: raw, else: "") do
      {hours, ""} when hours in 0..720 -> {:ok, hours * 60}
      _ -> {:error, :invalid_hours}
    end
  end

  defp lead_minutes(_, _), do: {:ok, 1440}

  defp choice(raw, options),
    do: Enum.find_value(options, fn {key, _} -> if to_string(key) == raw, do: key end)

  defp choices(options), do: Enum.map(options, fn {key, label} -> {label, key} end)
end

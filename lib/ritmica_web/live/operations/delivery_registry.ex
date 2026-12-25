defmodule RitmicaWeb.OperationsLive.DeliveryRegistry do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  import RitmicaWeb.OperationsLive.RegistryFilters, only: [period: 1, time: 2]
  alias Ritmica.{Notifications, Waitlist}
  alias RitmicaWeb.{OperationsNavigation, StudioPaths}
  alias RitmicaWeb.OperationsLive.RegistryFilters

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
  embed_templates("notification_rules.html")

  def settings(actor, org, params) do
    with {:ok, rules} <- Notifications.list_rules(actor, org.id),
         {:ok, transport} <- Notifications.transport_status(actor, org.id) do
      events = events(org)
      rules = Map.new(rules, &{{&1.event, &1.channel}, &1})

      ready = %{
        push: Notifications.campaign_channel_available?(org.id, :push),
        sms: transport.sms?,
        email: transport.email.configured
      }

      rows =
        for {event, label} <- events do
          enabled =
            for {channel, _} <- channels(),
                match?(%{enabled: true}, rules[{event, channel}]),
                do: channel

          %{
            event: event,
            label: label,
            enabled: enabled,
            timing: timing(event, rules, enabled),
            status: rule_status(rules, ready, event, enabled)
          }
        end

      selected = choice(params["rule"], events)

      {:ok,
       %{
         rules: rules,
         events: events,
         rule_rows: rows,
         rule_editor: Enum.find(rows, &(&1.event == selected)),
         invalid_rule?: is_binary(params["rule"]) and is_nil(selected),
         history_return: history_return(params["return_delivery"]),
         email_sender: transport.email.sender,
         ready: ready
       }}
    end
  end

  defp rule_status(rules, _ready, event, []) do
    if Enum.any?(channels(), fn {channel, _} -> Map.has_key?(rules, {event, channel}) end),
      do: :disabled,
      else: :unconfigured
  end

  defp rule_status(_rules, ready, _event, channels) do
    if Enum.all?(channels, &ready[&1]), do: :configured, else: :attention
  end

  defp rule_state(:disabled), do: gettext("Выключено")
  defp rule_state(:unconfigured), do: gettext("Нет настройки")
  defp rule_state(:configured), do: gettext("Настроено")
  defp rule_state(:attention), do: gettext("Канал требует внимания")

  defp rule_tone(:configured), do: :success
  defp rule_tone(status) when status in [:attention, :unconfigured], do: :warning
  defp rule_tone(_), do: :neutral

  defp events(org) do
    Enum.reject(localized_events(), fn {event, _} ->
      event in [:refund_started, :refund_completed] and :payments not in org.enabled_blocks
    end)
  end

  def load(actor, %{org: org, branch: branch}, params) do
    waitlist? = OperationsNavigation.waitlist_available?(org)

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
           if(waitlist?,
             do:
               page(
                 :wait,
                 actor,
                 org.id,
                 branch.id,
                 %{filters | limit: max(0, @page_size + 1 - length(deliveries))},
                 params["before_wait"]
               ),
             else: {:ok, []}
           ),
         {:ok, detail} <- detail(actor, org, branch.id, params["record"]) do
      {:ok,
       %{
         events: events(org) ++ if(waitlist?, do: [waitlist: event_label(:waitlist)], else: []),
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
              case kind do
                "delivery" ->
                  Notifications.delivery_overview(actor, org.id, filters)

                "wait" ->
                  if OperationsNavigation.waitlist_available?(org),
                    do: Waitlist.sms_deliveries(actor, org.id, branch, filters),
                    else: {:ok, []}
              end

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

  defp detail_kind({kind, _}), do: kind
  defp detail_kind(_), do: nil
  defp detail_row({_, row}), do: row
  defp detail_row(_), do: nil

  defp rule_path(org, branch, params),
    do: StudioPaths.path(org, "notifications", branch, params)

  defp rule_history(org, branch, event, channel \\ nil) do
    params = %{"event" => event, "origin_rule" => event}
    path(org, branch, if(channel, do: Map.put(params, "channel", channel), else: params))
  end

  defp rule_close(org, branch, %{"record" => _} = params), do: path(org, branch, params)
  defp rule_close(org, branch, _params), do: rule_path(org, branch, %{})

  defp history_return(raw) when is_binary(raw) and byte_size(raw) <= 6_000 do
    RegistryFilters.params(:notifications, URI.decode_query(raw))
  rescue
    ArgumentError -> %{}
  end

  defp history_return(_), do: %{}

  defp history_source(org, branch, params) do
    if event = choice(params["origin_rule"], events(org)),
      do: rule_path(org.id, branch.id, %{"rule" => event})
  end

  defp failure_source(org, branch, params, event) do
    if Keyword.has_key?(events(org), event),
      do:
        rule_path(org.id, branch.id, %{
          "rule" => event,
          "return_delivery" => URI.encode_query(params)
        })
  end

  defp channels, do: localized_channels()
  defp states, do: localized_states()
  def event_label(:waitlist), do: gettext("Приглашение из очереди")
  def event_label(event), do: Keyword.get(localized_events(), event, to_string(event))

  defp channel_label(channel), do: Keyword.fetch!(channels(), channel)
  defp timing(:confirmed, _, _), do: gettext("При подтверждении записи")
  defp timing(:rescheduled, _, _), do: gettext("При переносе записи")
  defp timing(:cancelled, _, _), do: gettext("При отмене записи")
  defp timing(:refund_started, _, _), do: gettext("При начале возврата")
  defp timing(:refund_completed, _, _), do: gettext("При завершении возврата")
  defp timing(:repeat_visit, _, _), do: gettext("После визита, по интервалу услуги")

  defp timing(:reminder, rules, enabled) do
    offsets =
      enabled
      |> Enum.map(&rules[{:reminder, &1}].lead_minutes)
      |> Enum.uniq()

    case offsets do
      [] -> gettext("Перед началом визита")
      [minutes] -> reminder_lead(minutes)
      _ -> gettext("Перед началом визита · сроки по каналам")
    end
  end

  defp reminder_lead(0), do: gettext("0 ч · по общему правилу без отправки")

  defp reminder_lead(minutes) when rem(minutes, 60) == 0,
    do: gettext("До начала визита · %{hours} ч", hours: div(minutes, 60))

  defp reminder_lead(minutes), do: gettext("До начала визита · %{minutes} мин", minutes: minutes)

  defp event_condition(:repeat_visit),
    do:
      gettext(
        "Нужны завершённый визит, интервал повторной записи в услуге и действующее согласие клиента на маркетинг."
      )

  defp event_condition(:confirmed),
    do: gettext("Отправку подтверждения можно отключить в конкретном визите.")

  defp event_condition(:reminder),
    do: gettext("В конкретном визите можно изменить срок напоминания или отключить его.")

  defp event_condition(_), do: nil

  defp rule_enabled(rules, event, channel, draft) do
    if draft["event"] == to_string(event),
      do: draft[to_string(channel)] == "on",
      else: match?(%{enabled: true}, rules[{event, channel}])
  end

  defp reminder_hours(rules, draft) do
    offsets =
      for {channel, _} <- channels(),
          %{enabled: true, lead_minutes: minutes} <- [rules[{:reminder, channel}]],
          uniq: true,
          do: minutes

    draft["hours"] ||
      case offsets do
        [] ->
          case Enum.find_value(channels(), fn {channel, _} -> rules[{:reminder, channel}] end) do
            nil -> 24
            %{lead_minutes: minutes} when rem(minutes, 60) == 0 -> div(minutes, 60)
            _ -> nil
          end

        [minutes] when rem(minutes, 60) == 0 ->
          div(minutes, 60)

        _ ->
          nil
      end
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

  defp delivery_tone(status) when status in [:delivered, "delivered"], do: :success
  defp delivery_tone(status) when status in [:failed, "failed"], do: :error
  defp delivery_tone(status) when status in [:unknown, "unknown"], do: :warning
  defp delivery_tone(_), do: :neutral

  defp delivery_next_step(status) when status in [:unknown, "unknown"],
    do:
      gettext(
        "Сверьте статус у провайдера перед любым повтором. Ritmica не отправляет сообщение снова автоматически при неизвестном результате."
      )

  defp delivery_next_step(status) when status in [:failed, "failed"],
    do: gettext("Проверьте канал и причину ошибки перед следующей попыткой.")

  defp delivery_next_step(_), do: nil

  defp delivery_reason("consent_revoked"), do: gettext("Согласие отозвано")
  defp delivery_reason("no_verified_contact"), do: gettext("Нет подтверждённого контакта")

  defp delivery_reason("contact_missing_or_changed"),
    do: gettext("Контакт отсутствует или изменился")

  defp delivery_reason("refund_share_unverified"),
    do: gettext("Сумма возврата по записи не подтверждена")

  defp delivery_reason("no_refund_on_share"), do: gettext("Для этой записи возврат не начислен")
  defp delivery_reason("provider_rejected"), do: gettext("Провайдер отклонил сообщение")
  defp delivery_reason("provider_timeout"), do: gettext("Провайдер не ответил вовремя")
  defp delivery_reason(raw) when raw in ["failed", "skipped", "accepted", "delivered"], do: nil
  defp delivery_reason(nil), do: nil
  defp delivery_reason(_), do: gettext("Подробности результата недоступны")

  defp lead_minutes(:reminder, %{"hours" => raw}) do
    case Integer.parse(if is_binary(raw), do: raw, else: "") do
      {hours, ""} when hours in 0..720 -> {:ok, hours * 60}
      _ -> {:error, :invalid_hours}
    end
  end

  defp lead_minutes(:reminder, _), do: {:error, :invalid_hours}
  defp lead_minutes(_, _), do: {:ok, 1440}

  defp choice(raw, options),
    do: Enum.find_value(options, fn {key, _} -> if to_string(key) == raw, do: key end)

  defp choices(options), do: Enum.map(options, fn {key, label} -> {label, key} end)
end

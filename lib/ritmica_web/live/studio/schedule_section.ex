defmodule RitmicaWeb.StudioLive.ScheduleSection do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1, id: 1]
  import RitmicaWeb.StudioLive.Editor, only: [editor: 1, value: 3]

  alias Ritmica.{Access, Catalog, Scheduling, ShiftCancellations, Workplace}
  alias Ritmica.Scheduling.Rule
  alias RitmicaWeb.StudioLive

  @impl true
  def mount(socket),
    do:
      {:ok,
       assign(socket, status: nil, challenge: nil, preview: nil, availability: nil, version: nil)}

  @impl true
  def update(assigns, socket) do
    preview = assigns.data.saved_preview

    socket =
      if preview != socket.assigns.preview or assigns.version != socket.assigns.version,
        do: assign(socket, challenge: nil, availability: nil),
        else: socket

    {:ok, socket |> assign(assigns) |> assign(preview: preview, actor: assigns.context.actor)}
  end

  @impl true
  def handle_event(event, params, socket) do
    %{context: context} = socket.assigns

    case Workplace.authenticate(context.token, "staff") do
      {:ok, %{account_id: actor}} when actor == context.actor -> command(event, params, socket)
      _ -> {:noreply, redirect(socket, to: "/admin/sign-in")}
    end
  end

  defp localized_weekdays(),
    do: [
      gettext("Понедельник"),
      gettext("Вторник"),
      gettext("Среда"),
      gettext("Четверг"),
      gettext("Пятница"),
      gettext("Суббота"),
      gettext("Воскресенье")
    ]

  def load(actor, org, branch, params) do
    with {:ok, performers} <- Catalog.branch_performers(actor, org, branch && branch.id),
         {:ok, performer} <- choose(performers, params["performer"]),
         {:ok, rules} <- load_rules(actor, org, branch, performer),
         {:ok, offerings} <- Catalog.list_offerings(actor, org, branch && branch.id),
         {:ok, services} <- Catalog.branch_services(actor, org, branch.id),
         {:ok, can_cancel} <-
           Access.run(actor, org, :member, &{:ok, Access.bulk_cancellation?(&1)}) do
      day = selected_day(params["day"], branch)

      with {:ok, saved_preview, progress} <-
             load_operation(actor, org, branch, performer, day, params["operation"]) do
        {:ok,
         %{
           performers: performers,
           performer: performer,
           rules: rules,
           day: day,
           offerings: offerings,
           availability_services: services,
           can_cancel: can_cancel,
           progress: progress,
           saved_preview: saved_preview
         }}
      end
    end
  end

  defp load_rules(_, _, _, nil), do: {:ok, []}

  defp load_rules(actor, org, branch, performer),
    do: Scheduling.list_rules(actor, org, branch.id, performer.id)

  defp selected_day(raw, branch) do
    case Date.from_iso8601(search(raw)) do
      {:ok, %Date{year: year} = day} when year in 1900..2199 -> day
      _ -> Scheduling.Calendar.local_date(DateTime.utc_now(), branch)
    end
  end

  defp load_operation(_, _, _, _, _, nil), do: {:ok, nil, nil}

  defp load_operation(actor, org, branch, performer, day, raw) do
    with %{id: performer_id} <- performer,
         value when is_integer(value) <- id(raw),
         {:ok, %{cancellation: operation} = result} <-
           ShiftCancellations.progress(actor, org, value),
         true <-
           operation.branch_id == branch.id and operation.session_id == nil and
             operation.performer_id == performer_id and operation.day == day do
      case operation do
        %{status: :preview, actor_id: ^actor} -> {:ok, operation, nil}
        %{status: :preview} -> {:error, :not_found}
        _ -> {:ok, nil, result}
      end
    else
      _ -> {:error, :not_found}
    end
  end

  defp schedule_path(data, extra \\ %{}) do
    params = Map.merge(%{"day" => data.day, "performer" => data.performer.id}, extra)
    StudioLive.path(data.org.id, "schedule", data.branch.id, params)
  end

  defp command(
         "availability",
         %{"service" => raw},
         %{assigns: %{actor: actor, data: %{section: "schedule", performer: performer} = data}} =
           socket
       )
       when not is_nil(performer) do
    case Scheduling.availability(
           actor,
           data.org.id,
           data.branch.id,
           id(raw),
           data.day,
           performer.id
         ) do
      {:ok, result} ->
        {:noreply, assign(socket, availability: result.slots, status: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, availability: nil, status: error_message(reason))}
    end
  end

  defp command(
         "preview-shift",
         _,
         %{assigns: %{actor: actor, data: %{section: "schedule", performer: performer} = data}} =
           socket
       )
       when not is_nil(performer) do
    show_preview(
      assign(socket, status: nil),
      ShiftCancellations.preview(actor, data.org.id, data.branch.id, performer.id, data.day)
    )
  end

  defp command(
         "dismiss-preview",
         _,
         %{assigns: %{data: %{section: "schedule", performer: performer} = data}} = socket
       )
       when not is_nil(performer),
       do:
         {:noreply,
          socket |> assign(status: nil) |> push_patch(to: schedule_path(data), replace: true)}

  defp command(
         "request-shift-code",
         _,
         %{assigns: %{actor: actor, browser: browser, ip: ip, data: data, preview: preview}} =
           socket
       )
       when not is_nil(preview) do
    case ShiftCancellations.request_code(
           actor,
           data.org.id,
           preview.id,
           preview.digest,
           browser,
           ip
         ) do
      {:ok, challenge} ->
        {:noreply,
         assign(socket, challenge: challenge, status: gettext("Код отправлен на почту."))}

      {:error, :stale_preview} ->
        recalculate(socket)

      {:error, reason} ->
        {:noreply, assign(socket, status: error_message(reason))}
    end
  end

  defp command(
         "confirm-shift",
         %{"phrase" => phrase, "code" => code},
         %{
           assigns: %{
             actor: actor,
             browser: browser,
             data: data,
             preview: preview,
             challenge: challenge
           }
         } = socket
       )
       when not is_nil(preview) and not is_nil(challenge) and is_binary(phrase) do
    with true <- String.trim(phrase) == cancel_phrase(preview),
         {:ok, proof} <-
           ShiftCancellations.confirm_code(
             actor,
             data.org.id,
             preview.id,
             preview.digest,
             browser,
             challenge,
             code
           ),
         {:ok, result} <-
           ShiftCancellations.confirm(actor, data.org.id, preview.id, preview.digest, proof) do
      {:noreply,
       socket
       |> assign(status: nil)
       |> push_patch(to: schedule_path(data, %{"operation" => result.id}))}
    else
      false -> {:noreply, assign(socket, status: gettext("Введите фразу из расчёта."))}
      {:error, :stale_preview} -> recalculate(socket)
      {:error, reason} -> {:noreply, assign(socket, status: error_message(reason))}
    end
  end

  defp command(_, _, socket), do: {:noreply, socket}

  defp recalculate(%{assigns: %{actor: actor, data: data}} = socket) do
    notice = gettext("Состав смены изменился. Проверьте новый расчёт и запросите новый код.")

    result =
      ShiftCancellations.preview(actor, data.org.id, data.branch.id, data.performer.id, data.day)

    show_preview(assign(socket, status: notice), result)
  end

  defp show_preview(%{assigns: %{data: data}} = socket, {:ok, preview}) do
    {:noreply,
     socket
     |> push_patch(to: schedule_path(data, %{"operation" => preview.id}), replace: true)}
  end

  defp show_preview(socket, {:error, reason}),
    do: {:noreply, assign(socket, preview: nil, challenge: nil, status: error_message(reason))}

  defp cancel_phrase(preview) do
    total = preview.summary["visit_count"] + preview.summary["participant_count"]
    gettext("Снять смену: %{total}", total: total)
  end

  defp kinds,
    do: [
      {gettext("Смена"), "shift"},
      {gettext("Перерыв"), "break"},
      {gettext("Закрытое время"), "closed"}
    ]

  defp weekdays, do: Enum.with_index(localized_weekdays(), 1)
  defp date_label(%{day: %Date{} = day}), do: Calendar.strftime(day, "%d.%m.%Y")
  defp date_label(%{weekday: day}), do: Enum.at(localized_weekdays(), day - 1)

  defp kind_label(kind),
    do: Enum.find_value(kinds(), &if(elem(&1, 1) == to_string(kind), do: elem(&1, 0)))

  defp hour(%Time{} = time), do: Calendar.strftime(time, "%H:%M")
  defp hour(nil), do: nil
  defp hour(value), do: value

  defp relevant?(%Rule{kind: :skip_break}, _day), do: false
  defp relevant?(rule, day), do: rule.day == day or rule.weekday == Date.day_of_week(day)

  defp money(minor),
    do: "#{div(minor, 100)},#{String.pad_leading(to_string(rem(minor, 100)), 2, "0")}"

  defp amounts(preview) do
    for {status, currencies} <- preview.summary["amounts"] || %{},
        {currency, amount} <- currencies,
        do: {status, currency, amount}
  end

  defp payment_label("succeeded"), do: gettext("Оплата подтверждена")
  defp payment_label("pending"), do: gettext("Оплата ожидается")
  defp payment_label("review"), do: gettext("Оплата сверяется")
  defp payment_label("canceled"), do: gettext("Оплата отменена")
  defp payment_label(_), do: gettext("Оплата")

  defp refund_text(payment) do
    " · #{refund_label(payment["refund"])} #{money(payment["refund_minor"])} #{payment["currency"]}"
  end

  defp refund_label("succeeded"), do: gettext("Возвращено")
  defp refund_label("failed"), do: gettext("Ошибка возврата")
  defp refund_label("canceled"), do: gettext("Возврат отменён")
  defp refund_label(_), do: gettext("Возврат в обработке")

  defp slot_time(slot, branch) do
    slot.starts_at |> DateTime.shift_zone!(branch.time_zone) |> Calendar.strftime("%H:%M")
  end

  defp availability_options(offerings, performer, services) do
    eligible = for o <- offerings, o.performer_id == performer.id, do: o.service_id
    services |> Enum.filter(&(&1.id in eligible)) |> options()
  end

  defp schedule_fields(assigns) do
    ~H"""
    <.field id={"schedule-#{(@rule && @rule.id) || :new}-kind"} name="kind" label={gettext("Правило")} type="select" options={kinds()} value={value(@values, @rule, "kind") || :shift} error={@errors["kind"]} />
    <.field name="day" label={gettext("Дата")} type="date" value={selected(@values, "day", if(@rule, do: @rule.day, else: @day))} error={@errors["day"]} />
    <.field id={"schedule-#{(@rule && @rule.id) || :new}-weekday"} name="weekday" label={gettext("Или повторять по дням недели")} type="select" options={[{gettext("Без повтора"), ""} | weekdays()]} value={value(@values, @rule, "weekday")} error={@errors["weekday"]} />
    <div :if={to_string(value(@values, @rule, "kind")) != "closed"} class="admin-filters">
      <.field name="starts_at" label={gettext("Начало")} type="time" value={hour(value(@values, @rule, "starts_at"))} error={@errors["starts_at"]} />
      <.field name="ends_at" label={gettext("Окончание")} type="time" value={hour(value(@values, @rule, "ends_at"))} error={@errors["ends_at"]} />
    </div>
    """
  end

  defp save_rule(actor, org, data, rule, params) do
    attrs = Map.take(params, ~w(kind starts_at ends_at day weekday))
    Scheduling.save_rule(actor, org, data.branch.id, data.performer.id, attrs, rule && rule.id)
  end

  defp choose(items, nil), do: {:ok, List.first(items)}
  defp choose(items, raw), do: Access.found(Enum.find(items, &(&1.id == id(raw))))
  defp search(text) when is_binary(text), do: String.slice(text, 0, 160)
  defp search(_), do: ""
  defp selected(values, key, fallback), do: Map.get(values, key, fallback)
  defp error_message(reason), do: StudioLive.error_message(reason)
end

defmodule RitmicaWeb.JournalEditor do
  @moduledoc false
  use Phoenix.LiveComponent

  alias Ritmica.{Bookings, Catalog, Customers, Notes, Scheduling, Workplace}

  embed_templates("journal_editor_new.html")
  alias Ritmica.Scheduling.{Calendar, Recurrence, Visit}

  @attendance %{"waiting" => :waiting, "acknowledged" => :acknowledged, "arrived" => :arrived}

  @impl true
  def update(assigns, socket) do
    reset? =
      !Map.has_key?(socket.assigns, :context) ||
        (assigns.kind == :new &&
           (assigns.initial != socket.assigns.initial ||
              assigns.context.branch.id != socket.assigns.context.branch.id))

    socket = assign(socket, assigns)

    if reset? do
      mode =
        cond do
          assigns.kind == :new && assigns.initial["kind"] == "break" -> "break"
          assigns.kind == :new -> "book"
          assigns.kind == :notes -> "note"
          assigns.initial -> "move"
          true -> nil
        end

      {:ok, reset(socket, mode)}
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_event(event, params, socket) do
    context = socket.assigns.context

    case Workplace.authenticate(context.work_token, context.purpose) do
      {:ok, %{account_id: actor}} when actor == context.actor ->
        {:noreply, dispatch(event, params, socket)}

      _ ->
        send(self(), :workplace_access_changed)
        {:noreply, socket}
    end
  rescue
    DBConnection.ConnectionError ->
      {:noreply,
       assign(socket, error: "Ответ сервера потерян. Повторите отправку с теми же данными.")}
  end

  defp dispatch("action", %{"mode" => mode}, socket) do
    allowed =
      if socket.assigns.kind == :new, do: ["book", "break"], else: actions(socket.assigns.context)

    if mode in allowed and mode != socket.assigns.mode, do: reset(socket, mode), else: socket
  end

  defp dispatch("dismiss", _, socket), do: reset(socket, nil)

  defp dispatch("edit", %{"entry" => attrs}, socket) when is_map(attrs) do
    socket
    |> assign(
      form: attrs,
      preview: if(socket.assigns.mode == "correct", do: socket.assigns.preview),
      error: nil
    )
    |> load_choices()
  end

  defp dispatch("preview", _, socket) do
    attrs = socket.assigns.form
    socket = assign(socket, preview: nil, error: nil)
    %{mode: mode, context: ctx, revision: revision} = socket.assigns

    result =
      case mode do
        "repeat" ->
          repeat_preview(ctx, attrs)

        "correct" ->
          Bookings.preview_correction(
            ctx.actor,
            ctx.organization.id,
            ctx.visit.id,
            revision,
            correction_target(ctx.visit)
          )

        _ ->
          {:error, :invalid_input}
      end

    case result do
      {:ok, preview} -> assign(socket, preview: preview)
      {:error, reason} -> assign(socket, error: error_message(reason, ctx.branch))
    end
  end

  defp dispatch("save", %{"entry" => attrs, "key" => key}, socket)
       when is_map(attrs) and is_binary(key) do
    %{mode: mode, context: ctx, preview: preview, revision: revision} = socket.assigns

    if key == socket.assigns.key && (mode in ["book", "break", "note"] or mode in actions(ctx)) do
      case execute(mode, attrs, ctx, revision, key, preview) do
        {:ok, id, notice} ->
          if ctx.visit do
            Phoenix.PubSub.broadcast(
              Ritmica.PubSub,
              Visit.topic(ctx.organization.id, ctx.visit.id),
              :visit_changed
            )
          end

          case mode do
            "book" -> send(self(), {:journal_created, id, attrs["day"]})
            "break" -> send(self(), {:journal_break_saved, attrs["day"]})
            _ -> send(self(), {:journal_saved, id})
          end

          socket |> reset(if(mode in ["note", "break"], do: mode)) |> assign(notice: notice)

        {:error, reason} ->
          socket
          |> assign(form: attrs, error: error_message(reason, ctx.branch))
          |> load_choices()
      end
    else
      assign(socket, error: "Действие недоступно. Обновите карточку визита.")
    end
  end

  defp dispatch(
         "create-customer",
         %{"customer" => attrs, "customer_key" => key},
         %{assigns: %{mode: "book", adding_customer: true, customer_key: key}} = socket
       )
       when is_map(attrs) do
    %{context: ctx, form: form} = socket.assigns
    attrs = Map.take(attrs, ["name", "phone"])

    attrs =
      case positive_id(form["performer"]) do
        {:ok, id} -> Map.put(attrs, "performer_id", id)
        _ -> attrs
      end

    case Customers.create(ctx.actor, ctx.organization.id, ctx.branch.id, attrs, key) do
      {:ok, customer} ->
        assign(socket,
          adding_customer: false,
          selected_customer: customer,
          form: Map.put(form, "customer", to_string(customer.id)),
          customer_error: nil
        )

      {:error, reason} ->
        assign(socket, customer_error: error_message(reason, ctx.branch))
    end
  end

  defp dispatch("new-customer", _, %{assigns: %{mode: "book"}} = socket),
    do:
      assign(socket,
        adding_customer: true,
        customer_error: nil,
        customer_key: Workplace.random_token()
      )

  defp dispatch("existing-customer", _, %{assigns: %{mode: "book"}} = socket),
    do: assign(socket, adding_customer: false, customer_error: nil)

  defp dispatch(_, _, socket), do: socket

  defp reset(socket, mode) do
    ctx = socket.assigns.context
    visit = ctx.visit

    initial =
      if socket.assigns.kind == :new or mode == "move",
        do: socket.assigns.initial || %{},
        else: %{}

    local = initial["local"] || if(visit, do: local_input(visit.starts_at, ctx.branch))
    {day, starts} = parse_local(local, ctx.day)
    day = if mode == "repeat", do: Date.add(day, 7), else: day
    people = people(ctx)

    form = %{
      "day" => Date.to_iso8601(day),
      "time" => Time.to_iso8601(starts, :extended) |> String.slice(0, 5),
      "end" => Time.to_iso8601(Time.add(starts, 30, :minute), :extended) |> String.slice(0, 5),
      "performer" =>
        initial["performer"] ||
          if(visit, do: to_string(visit.performer.id), else: default_id(people)),
      "service" => if(visit, do: to_string(visit.service_id)),
      "count" => "2",
      "every" => "1",
      "attendance" => if(visit, do: to_string(visit.attendance)),
      "initiative" => "studio"
    }

    socket
    |> assign(
      mode: mode,
      form: form,
      key: Workplace.random_token(),
      revision: visit && visit.revision,
      error: nil,
      notice: nil,
      slots: [],
      preview: nil,
      customers: [],
      notes: [],
      selected_customer: nil,
      adding_customer: false,
      customer_key: nil,
      offerings: if(mode == "book", do: offerings(ctx), else: []),
      customer_error: nil,
      choice_error: nil
    )
    |> load_choices()
  end

  defp load_choices(%{assigns: %{mode: "note", context: ctx}} = socket) do
    case Notes.booking_notes(ctx.actor, ctx.organization.id, ctx.visit.id) do
      {:ok, notes} -> assign(socket, notes: notes)
      {:error, _} -> assign(socket, choice_error: "Не удалось загрузить заметки.")
    end
  end

  defp load_choices(%{assigns: %{mode: mode, context: ctx, form: form}} = socket)
       when mode in ["book", "move"] do
    slots =
      with {:ok, day} <- date(form["day"]),
           {:ok, staff} <- positive_id(form["performer"]),
           {:ok, service} <- service_id(ctx, form),
           {:ok, %{slots: slots}} <- available_slots(ctx, day, staff, service) do
        slots
      else
        _ -> []
      end

    selected =
      Enum.find([socket.assigns.selected_customer | socket.assigns.customers], fn
        nil -> false
        client -> to_string(client.id) == form["customer"]
      end)

    customers = if mode == "book", do: search_customers(ctx, form["query"] || ""), else: {:ok, []}

    case customers do
      {:ok, rows} ->
        assign(socket,
          slots: slots,
          customers: rows,
          selected_customer: selected,
          choice_error: nil
        )

      {:error, _} ->
        assign(socket,
          slots: slots,
          customers: [],
          choice_error: "Не удалось загрузить клиентов."
        )
    end
  end

  defp load_choices(socket), do: socket

  defp offerings(ctx) do
    case Catalog.list_offerings(ctx.actor, ctx.organization.id, ctx.branch.id) do
      {:ok, rows} -> rows
      _ -> []
    end
  end

  defp service_matches?(service, query) do
    String.contains?(String.downcase(service.name), String.downcase(String.trim(query || "")))
  end

  defp booking_services(assigns) do
    services = Map.new(assigns.context.services, &{&1.id, &1})
    staff = assigns.form["performer"]

    assigns.offerings
    |> Enum.filter(&(staff in [nil, ""] || to_string(&1.performer_id) == staff))
    |> Enum.uniq_by(& &1.service_id)
    |> Enum.flat_map(fn offer ->
      case services[offer.service_id] do
        nil -> []
        service -> [{service, offer}]
      end
    end)
    |> Enum.sort_by(fn {service, _} -> service.name end)
  end

  defp available_slots(%{visit: %{id: id}} = ctx, day, staff, _service),
    do:
      Scheduling.reschedule_availability(
        ctx.actor,
        ctx.organization.id,
        ctx.branch.id,
        id,
        day,
        staff
      )

  defp available_slots(ctx, day, staff, service),
    do:
      Scheduling.availability(ctx.actor, ctx.organization.id, ctx.branch.id, service, day, staff)

  defp search_customers(ctx, value) when is_binary(value) do
    phone? = contact_access?(ctx.organization) && Regex.match?(~r/^\+?[0-9][0-9 ().-]*$/u, value)
    criteria = if phone?, do: {:phone, value}, else: {:name, value}

    case Customers.search(ctx.actor, ctx.organization.id, ctx.branch.id, criteria) do
      {:ok, %{rows: rows}} -> {:ok, rows}
      {:error, :invalid_phone} -> {:ok, []}
      error -> error
    end
  end

  defp search_customers(_, _), do: {:error, :invalid_input}

  defp contact_access?(org), do: org.role == :owner || org.view_contacts

  defp execute("book", form, ctx, _revision, key, _) when ctx.organization.role != :performer do
    with {:ok, customer} <- positive_id(form["customer"]),
         {:ok, request} <- request(ctx, form) do
      booking_result(Bookings.book(ctx.actor, ctx.organization.id, key, customer, [request]))
    end
  end

  defp execute("break", form, ctx, _revision, key, _) when ctx.organization.role != :performer do
    with {:ok, day} <- date(form["day"]),
         {:ok, starts} <- time(form["time"]),
         {:ok, ends} <- time(form["end"]),
         {:ok, staff} <- positive_id(form["performer"]),
         {:ok, [_]} <-
           Scheduling.add_break(
             ctx.actor,
             ctx.organization.id,
             ctx.branch.id,
             staff,
             day,
             starts,
             ends,
             key
           ) do
      {:ok, nil, "Перерыв добавлен. Интервал закрыт для записи."}
    end
  end

  defp execute("move", form, ctx, revision, key, _) do
    with {:ok, request} <- request(ctx, form),
         :ok <- different_slot(ctx.visit, request) do
      booking_result(
        Bookings.staff_reschedule(
          ctx.actor,
          ctx.organization.id,
          key,
          ctx.visit.id,
          revision,
          request
        )
      )
    end
  end

  defp execute("repeat", form, ctx, _, key, preview) do
    with %{selection: ^form, rows: rows} <- preview,
         true <- Enum.all?(rows, & &1.free?),
         {:ok, recurrence} <- recurrence(form) do
      visit = ctx.visit

      request = %{
        branch_id: ctx.branch.id,
        service_id: visit.service_id,
        performer_id: visit.performer.id,
        comment: visit.comment
      }

      case Bookings.book_weekly(
             ctx.actor,
             ctx.organization.id,
             key,
             visit.customer.id,
             request,
             recurrence
           ) do
        {:ok, ids} -> {:ok, nil, "Создано повторных записей: #{length(ids)}."}
        error -> error
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :preview_required}
    end
  end

  defp execute("attendance", form, ctx, revision, key, _) do
    with {:ok, value} <- Map.fetch(@attendance, form["attendance"]),
         {:ok, _} <-
           Visit.mark_attendance(
             ctx.actor,
             ctx.organization.id,
             ctx.visit.id,
             revision,
             key,
             value
           ) do
      {:ok, nil, "Отметка сохранена."}
    else
      :error -> {:error, :invalid_input}
      error -> error
    end
  end

  defp execute(mode, form, ctx, revision, key, _)
       when mode in ["cancel", "complete", "no-show"] do
    {status, initiative, reason} =
      case mode do
        "cancel" ->
          {:cancelled, if(form["initiative"] == "customer", do: :customer, else: :studio),
           form["reason"]}

        "complete" ->
          {:completed, :studio, "Услуга оказана"}

        "no-show" ->
          {:no_show, :studio, form["reason"]}
      end

    with {:ok, [_]} <-
           Bookings.staff_transition(
             ctx.actor,
             ctx.organization.id,
             key,
             ctx.visit.id,
             revision,
             status,
             reason,
             initiative
           ) do
      {:ok, nil, "Результат сохранён."}
    end
  end

  defp execute("correct", form, ctx, revision, key, %{target: target, token: token}) do
    with {:ok, _} <-
           Bookings.correct(
             ctx.actor,
             ctx.organization.id,
             ctx.visit.id,
             revision,
             target,
             form["reason"],
             key,
             token
           ) do
      {:ok, nil, "Результат исправлен."}
    end
  end

  defp execute("note", form, ctx, _, key, _) do
    with {:ok, _} <-
           Notes.create_booking_note(
             ctx.actor,
             ctx.organization.id,
             ctx.visit.id,
             form["body"],
             key
           ) do
      {:ok, nil, "Заметка добавлена."}
    end
  end

  defp execute(_, _, _, _, _, _), do: {:error, :invalid_input}

  defp different_slot(visit, request) do
    if visit.performer.id == request.performer_id &&
         DateTime.compare(visit.starts_at, request.starts_at) == :eq,
       do: {:error, :same_slot},
       else: :ok
  end

  defp booking_result({:ok, [id]}), do: {:ok, id, nil}
  defp booking_result(error), do: error

  defp request(ctx, form) do
    with {:ok, day} <- date(form["day"]),
         {:ok, time} <- time(form["time"]),
         {:ok, staff} <- positive_id(form["performer"]),
         {:ok, service} <- service_id(ctx, form),
         {:ok, start} <- resolve_start(day, time, ctx.branch, form["offset"]) do
      {:ok,
       %{
         branch_id: ctx.branch.id,
         performer_id: staff,
         service_id: service,
         starts_at: start,
         comment: if(ctx.visit, do: ctx.visit.comment, else: form["comment"])
       }}
    end
  end

  defp resolve_start(day, time, branch, offset) do
    case Calendar.local_times(day, time, branch) do
      [start] ->
        {:ok, start}

      [_, _] = starts ->
        case Enum.find(starts, &(DateTime.to_iso8601(&1) == offset)) do
          nil -> {:error, :ambiguous_time}
          start -> {:ok, start}
        end

      [] ->
        {:error, :missing_time}
    end
  end

  defp repeat_preview(ctx, form) do
    with {:ok, recurrence} <- recurrence(form),
         {:ok, starts} <-
           Recurrence.weekly(
             ctx.branch,
             recurrence.first_day,
             recurrence.time,
             recurrence.count,
             recurrence.every_weeks
           ) do
      visit = ctx.visit

      rows =
        for start <- starts do
          day = Calendar.local_date(start, ctx.branch)

          result =
            Scheduling.availability(
              ctx.actor,
              ctx.organization.id,
              ctx.branch.id,
              visit.service_id,
              day,
              visit.performer.id
            )

          free? =
            case result do
              {:ok, %{slots: slots}} ->
                Enum.any?(slots, &(DateTime.compare(&1.starts_at, start) == :eq))

              _ ->
                false
            end

          %{start: start, free?: free?}
        end

      {:ok, %{selection: form, rows: rows}}
    end
  end

  defp recurrence(form) do
    with {:ok, first_day} <- date(form["day"]),
         {:ok, time} <- time(form["time"]),
         {:ok, count} <- positive_id(form["count"]),
         {:ok, every} <- positive_id(form["every"]),
         true <- count <= 104 && every <= 52 do
      {:ok, %{first_day: first_day, time: time, count: count, every_weeks: every}}
    else
      _ -> {:error, :invalid_recurrence}
    end
  end

  defp submit_label("break"), do: "Добавить перерыв"
  defp submit_label("book"), do: "Создать запись"
  defp submit_label("move"), do: "Подтвердить перенос"
  defp submit_label("cancel"), do: "Подтвердить отмену"
  defp submit_label("complete"), do: "Подтвердить завершение"
  defp submit_label("no-show"), do: "Подтвердить неявку"
  defp submit_label("repeat"), do: "Создать повторения"
  defp submit_label("correct"), do: "Подтвердить исправление"
  defp submit_label("note"), do: "Добавить заметку"
  defp submit_label(_), do: "Сохранить отметку"

  defp booking_price(minor, currency) do
    rubles =
      minor
      |> div(100)
      |> Integer.to_string()
      |> String.replace(~r/\B(?=(\d{3})+(?!\d))/, " ")

    cents = rem(minor, 100)
    fraction = if cents == 0, do: "", else: "," <> String.pad_leading(to_string(cents), 2, "0")
    unit = if currency == "RUB", do: "₽", else: currency
    rubles <> fraction <> " " <> unit
  end

  defp money(minor), do: :erlang.float_to_binary(minor / 100, decimals: 2)

  defp action_label("attendance"), do: "Отметить посещение"
  defp action_label("move"), do: "Перенести"
  defp action_label("cancel"), do: "Отменить визит"
  defp action_label("repeat"), do: "Повторить запись"
  defp action_label("complete"), do: "Завершить визит"
  defp action_label("no-show"), do: "Не пришёл"
  defp action_label("correct"), do: "Исправить результат"

  defp actions(%{visit: %{can_edit_comment: true} = visit}) do
    ["cancel"] ++
      if(is_nil(visit.session_id), do: ["move", "repeat"], else: []) ++
      if(DateTime.before?(DateTime.utc_now(), visit.ends_at),
        do: ["attendance"],
        else: ["complete"]
      ) ++
      if(DateTime.before?(DateTime.utc_now(), visit.starts_at), do: [], else: ["no-show"])
  end

  defp actions(%{visit: %{status: status}, organization: %{role: role}})
       when status in [:completed, :no_show] and role in [:owner, :admin],
       do: ["correct"]

  defp actions(_), do: []

  defp correction_target(%{status: :completed}), do: :no_show

  defp correction_target(visit),
    do: if(DateTime.before?(DateTime.utc_now(), visit.ends_at), do: :confirmed, else: :completed)

  defp people(%{organization: %{role: :performer}, visit: visit}), do: [visit.performer]
  defp people(%{performers: performers}), do: performers

  defp default_id([%{id: id}]), do: to_string(id)
  defp default_id(_), do: nil

  defp service_id(%{visit: %{service_id: id}}, _), do: {:ok, id}
  defp service_id(_, form), do: positive_id(form["service"])

  defp selected_slots(assigns) do
    Enum.filter(
      assigns.slots,
      &(clock(&1.starts_at, assigns.context.branch) == assigns.form["time"])
    )
  end

  defp offset_options(assigns) do
    with {:ok, day} <- date(assigns.form["day"]),
         {:ok, time} <- time(assigns.form["time"]),
         [_, _] = offsets <- Calendar.local_times(day, time, assigns.context.branch) do
      offsets
    else
      _ -> []
    end
  end

  defp local_input(datetime, branch), do: format_local(datetime, branch, "%Y-%m-%dT%H:%M")
  defp clock(datetime, branch), do: format_local(datetime, branch, "%H:%M")

  defp format_local(datetime, branch, format),
    do: datetime |> DateTime.shift_zone!(branch.time_zone) |> Elixir.Calendar.strftime(format)

  defp parse_local(<<day::binary-size(10), "T", time::binary-size(5), _::binary>>, default) do
    with {:ok, day} <- date(day),
         {:ok, time} <- time(time),
         do: {day, time},
         else: (_ -> {default, ~T[09:00:00]})
  end

  defp parse_local(_, default), do: {default, ~T[09:00:00]}

  defp date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} when date.year in 1900..9800 -> {:ok, date}
      _ -> {:error, :invalid_date}
    end
  end

  defp date(_), do: {:error, :invalid_date}

  defp time(<<value::binary-size(5)>>) do
    case Time.from_iso8601(value <> ":00") do
      {:ok, time} -> {:ok, time}
      _ -> {:error, :invalid_time}
    end
  end

  defp time(_), do: {:error, :invalid_time}

  defp positive_id(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_input}
    end
  end

  defp positive_id(_), do: {:error, :invalid_input}

  defp error_message({:unavailable, rows}, branch) do
    times = Enum.map_join(rows, ", ", &format_local(&1.starts_at, branch, "%d.%m %H:%M"))
    "Время уже занято или недоступно: #{times}. Выберите другое время."
  end

  defp error_message({:stale, _}, _),
    do: "Визит изменился. Откройте действие заново и сверьте данные."

  defp error_message({:ambiguous_or_missing_local_time, days}, _),
    do: "Проверьте местное время в эти даты: #{Enum.join(days, ", ")}."

  defp error_message(%Ecto.Changeset{}, _),
    do: "Проверьте заполненные поля, включая формат телефона."

  defp error_message(:same_slot, _), do: "Выберите другое время или исполнителя."

  defp error_message(:break_unavailable, _),
    do: "Выберите свободный интервал в пределах одной смены и даты."

  defp error_message(:invalid_performer, _), do: "Сначала выберите исполнителя."
  defp error_message(:invalid_reason, _), do: "Укажите основание длиной до 255 символов."

  defp error_message(:invalid_recurrence, _),
    do: "Укажите дату, время, интервал от 1 до 52 недель и от 1 до 104 повторений."

  defp error_message(:preview_required, _), do: "Проверьте даты и выберите время без конфликтов."

  defp error_message(:stale_preview, _),
    do: "Условия изменились. Выполните предварительный расчёт снова."

  defp error_message(:unavailable, _), do: "Место уже занято или недоступно."

  defp error_message(:ambiguous_time, _),
    do: "Выберите смещение часового пояса для этого времени."

  defp error_message(:missing_time, _), do: "Такого местного времени в эту дату нет."

  defp error_message(:payment_adjustment_required, _),
    do: "Для переноса оплаченного визита выберите равнозначную запись до его начала."

  defp error_message(:payment_pending, _),
    do: "Перенос доступен после сверки платежа."

  defp error_message(:reconciliation_required, _), do: "Для исправления дождитесь сверки платежа."
  defp error_message(:too_early, _), do: "Действие пока недоступно по времени визита."

  defp error_message(:idempotency_conflict, _),
    do: "Команда уже принята с другими данными. Откройте действие заново."

  defp error_message(reason, _)
       when reason in [:forbidden, :not_found, :command_unavailable, :invalid_transition],
       do: "Действие недоступно для этого визита. Проверьте права, время и состояние записи."

  defp error_message(_, _), do: "Проверьте данные и доступность выбранного времени."
end

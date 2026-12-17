defmodule RitmicaWeb.NewJournalEntry do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent
  import RitmicaWeb.AdminFields, only: [booking_price: 2, field: 1]
  alias Ritmica.Scheduling.{BookingEditor, BookingSeries, Journal}
  import RitmicaWeb.JournalEntryFields
  alias Ritmica.{Bookings, Catalog, Customers, Permissions, Scheduling, Workplace}
  alias RitmicaWeb.CustomerPicker

  @impl true
  def update(assigns, socket) do
    reset? =
      !Map.has_key?(socket.assigns, :context) || socket.assigns.initial != assigns.initial ||
        socket.assigns.context.branch.id != assigns.context.branch.id ||
        socket.assigns.context.editor_access != assigns.context.editor_access

    socket = assign(socket, assigns)
    mode = if assigns.initial["kind"] == "break", do: "break", else: "book"
    {:ok, if(reset?, do: reset(socket, mode), else: socket)}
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
       assign(socket,
         error: gettext("Ответ сервера потерян. Повторите отправку с теми же данными.")
       )}
  end

  @panels ~w(services advanced series notifications history)
  @advanced ~w(comment categories color)
  defp dispatch("edit", %{"entry" => attrs} = params, socket) do
    target = List.last(params["_target"] || [])
    old = socket.assigns.form
    form = Map.merge(old, attrs)

    form =
      case target do
        "series_template" -> BookingSeries.apply_template(form, socket.assigns.templates)
        "service" -> set_service_time(form, socket.assigns.context.services)
        "end" -> duration_from_end(form)
        key when key in ["duration", "time"] -> sync_end(form)
        _ -> form
      end

    form =
      if target in ["day", "time"] && old["series_" <> target] in [nil, "", old[target]],
        do: Map.put(form, "series_" <> target, form[target]),
        else: form

    socket = assign(socket, form: form, error: nil, error_field: nil, customer_errors: %{})

    if target == "customer_query" || form["customer_query"] != old["customer_query"],
      do: lookup(socket),
      else: socket
  end

  defp dispatch("panel", %{"panel" => panel}, socket) when panel in @panels do
    socket
    |> assign(panel: panel)
    |> push_event("appointment:panel", %{panel: panel})
  end

  defp dispatch("status", %{"status" => status}, socket) do
    if Enum.any?(statuses(), &(elem(&1, 0) == status)),
      do: put_form(socket, "status", status),
      else: socket
  end

  defp dispatch("pins", %{"fields" => pins}, socket) when is_list(pins),
    do: assign(socket, pins: Enum.filter(@advanced, &(&1 in pins)))

  defp dispatch("pin", %{"field" => field}, socket) when field in @advanced do
    pins = socket.assigns.pins
    pins = if field in pins, do: List.delete(pins, field), else: pins ++ [field]
    socket |> assign(pins: pins) |> push_event("appointment:pins", %{fields: pins})
  end

  defp dispatch("pick", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.matches || [], &(to_string(&1.id) == id)) do
      nil ->
        socket

      client ->
        socket
        |> assign(
          matches: nil,
          creating_customer?: false,
          customer_errors: %{},
          picked: client,
          consent:
            !Map.has_key?(client, :candidate) && consent?(socket.assigns.context, client.id)
        )
        |> assign(
          form:
            Map.merge(socket.assigns.form, %{
              "customer" => id,
              "name" => client.name,
              "phone" => client.phone,
              "email" =>
                client.contact_email ||
                  if(!Map.has_key?(client, :candidate),
                    do: verified_email(socket.assigns.context, client.id)
                  )
            })
        )
    end
  end

  defp dispatch("customer-create", _, %{assigns: %{matches: []} = a} = socket) do
    query = a.form["customer_query"]

    if can_create_customer?(a.context) && CustomerPicker.searchable?(query) do
      socket
      |> assign(
        creating_customer?: true,
        matches: nil,
        customer_errors: %{},
        error: nil,
        error_field: nil
      )
      |> assign(form: Map.merge(a.form, CustomerPicker.prefill(query)))
    else
      socket
    end
  end

  defp dispatch("customer-search-again", _, socket) do
    form =
      socket.assigns.form
      |> Map.drop(~w(first_name last_name phone email))
      |> Map.merge(%{"customer" => "", "customer_query" => "", "name" => ""})

    assign(socket,
      form: form,
      creating_customer?: false,
      picked: nil,
      focus_customer_search?: true,
      matches: nil,
      consent: false,
      customer_errors: %{},
      error: nil,
      error_field: nil
    )
  end

  defp dispatch("add-category", _, socket) do
    %{context: ctx, form: f} = socket.assigns

    case BookingEditor.create_category(ctx.actor, ctx.organization.id, f["category_name"] || "") do
      {:ok, name} ->
        socket
        |> assign(categories: Enum.uniq(socket.assigns.categories ++ [name]), error: nil)
        |> put_form("categories", Enum.uniq(List.wrap(f["categories"]) ++ [name]))
        |> put_form("category_name", "")

      {:error, reason} ->
        assign(socket, error: error_message(reason, ctx.branch))
    end
  end

  defp dispatch("save-series-template", _, socket) do
    %{context: ctx, form: f} = socket.assigns

    case BookingSeries.save_template(ctx.actor, ctx.organization.id, ctx.branch.id, f) do
      {:ok, template} ->
        socket
        |> assign(
          templates: rows(BookingSeries.templates(ctx.actor, ctx.organization.id, ctx.branch.id)),
          error: nil
        )
        |> put_form("series_template", to_string(template.id))

      {:error, reason} ->
        assign(socket, error: error_message(reason, ctx.branch))
    end
  end

  defp dispatch("series-weekday", %{"day" => day}, socket) when day in ~w(1 2 3 4 5 6 7) do
    form = socket.assigns.form
    selected = BookingSeries.selected_weekdays(form, series_start_day(form))
    day = String.to_integer(day)

    selected =
      if day in selected, do: List.delete(selected, day), else: Enum.sort([day | selected])

    put_form(socket, "series_weekdays", selected)
  end

  defp dispatch("remove", _, socket), do: assign(socket, deleting: true)
  defp dispatch("keep", _, socket), do: assign(socket, deleting: false)

  defp dispatch(
         "confirm-remove",
         _,
         %{assigns: %{deleting: true, context: %{visit: %{id: id}} = ctx}} = socket
       ) do
    case Bookings.staff_transition(
           ctx.actor,
           ctx.organization.id,
           socket.assigns.key,
           id,
           socket.assigns.revision,
           :cancelled,
           "Отмена из журнала",
           :studio
         ) do
      {:ok, _} ->
        send(self(), {:journal_editor_closed, socket.assigns.form["day"]})
        socket

      {:error, reason} ->
        assign(socket, error: error_message(reason, ctx.branch), deleting: false)
    end
  end

  defp dispatch(
         "confirm-remove",
         _,
         %{assigns: %{deleting: true, initial: %{"reservation_id" => id}, context: ctx}} = socket
       ) do
    case Ritmica.Scheduling.BookingReservations.cancel(
           ctx.actor,
           ctx.organization.id,
           ctx.branch.id,
           id,
           socket.assigns.key
         ) do
      {:ok, _} ->
        send(self(), {:journal_editor_closed, socket.assigns.form["day"]})
        socket

      {:error, reason} ->
        assign(socket, deleting: false, error: error_message(reason, ctx.branch))
    end
  end

  defp dispatch(
         "save",
         %{"entry" => attrs, "key" => key, "operation" => mode} = payload,
         %{assigns: %{mode: mode}} = socket
       )
       when is_map(attrs) and is_binary(key) do
    ctx = socket.assigns.context
    form = Map.merge(socket.assigns.form, Map.delete(attrs, "customer_query"))

    form =
      if mode == "book" && !ctx.visit && !Map.has_key?(attrs, "duration") &&
           !Map.has_key?(attrs, "buffer"), do: set_service_time(form, ctx.services), else: form

    result =
      if mode == "break",
        do: execute("break", form, ctx, key),
        else:
          save_booking(
            Map.put(ctx, :picked, socket.assigns[:picked]),
            form,
            key,
            number(Map.get(payload, "revision", socket.assigns.revision)),
            socket.assigns.initial["reservation_id"]
          )

    case result do
      {:ok, id, _} ->
        message =
          cond do
            mode == "break" -> {:journal_break_saved, form["day"]}
            ctx.visit -> {:journal_editor_closed, form["day"]}
            true -> {:journal_created, id, form["day"]}
          end

        send(self(), message)
        push_event(socket, "journal:entry-result", %{key: key, saved: true})

      {:error, {:customer_fields, errors}} ->
        field = Enum.find(~w(first_name phone email)a, &Map.has_key?(errors, &1))

        assign(socket, form: form, creating_customer?: true, customer_errors: errors)
        |> push_event("journal:entry-result", %{key: key, saved: false, field: field})

      {:error, reason} ->
        {error, field} = booking_error(reason, ctx.branch)

        assign(socket, form: form, error: error, error_field: field)
        |> push_event("journal:entry-result", %{key: key, saved: false, field: field})
    end
  end

  defp dispatch(_, _, socket), do: socket

  defp validate_visitor(%{"other" => "true"} = form) do
    if String.trim(form["visitor_name"] || "") == "", do: {:error, :missing_visitor}, else: :ok
  end

  defp validate_visitor(_), do: :ok

  defp validate_customer(form) do
    cond do
      form["customer"] not in [nil, ""] ->
        :ok

      Map.has_key?(form, "first_name") ||
          (is_binary(form["name"]) && String.trim(form["name"]) != "") ->
        :ok

      true ->
        {:error, :customer_required}
    end
  end

  defp booking_error(:customer_required, _),
    do: {gettext("Выберите клиента или создайте нового."), "customer_query"}

  defp booking_error(:missing_visitor, branch),
    do: {error_message(:missing_visitor, branch), "visitor_name"}

  defp booking_error({:space, message}, _), do: {message, "space_id"}

  defp booking_error(reason, branch), do: {error_message(reason, branch), nil}

  defp save_booking(ctx, form, key, revision, reservation) do
    with :ok <- validate_customer(form),
         :ok <- validate_visitor(form),
         {:ok, req} <- request(%{ctx | visit: nil}, form),
         {:ok, status} <- status_atom(form["status"]),
         {:ok, duration} <- positive_id(form["duration"]) do
      opts = %{
        "color" => form["color"],
        "categories" => List.wrap(form["categories"]) |> Enum.reject(&(&1 == "")),
        "visitor_name" => if(form["other"] == "true", do: form["visitor_name"], else: ""),
        "confirmation" => form["confirmation"] == "true",
        "email_reminder_hours" => number(form["mail_hours"]),
        "other_reminder_hours" => number(form["other_hours"])
      }

      req =
        Map.merge(req, %{
          duration_minutes: duration,
          buffer_after_minutes: number(form["buffer"]),
          attendance: status,
          editor_fields: opts
        })

      case Ritmica.Repo.transaction(fn ->
             with {:ok, customer} <- customer_id(ctx, form, key),
                  {:ok, ids} <-
                    with_picked(ctx, customer, fn id ->
                      write_booking(ctx, key, id, req, form, revision, reservation)
                    end) do
               hd(ids)
             else
               {:error, reason} -> Ritmica.Repo.rollback(reason)
             end
           end) do
        {:ok, id} -> {:ok, id, nil}
        error -> error
      end
    end
  end

  defp with_picked(%{picked: %{id: id} = picked} = ctx, id, fun),
    do:
      Ritmica.Customers.with_selection(ctx.actor, ctx.organization.id, ctx.branch.id, picked, fun)

  defp with_picked(_, id, fun), do: fun.(id)

  defp write_booking(ctx, key, customer, req, form, revision, reservation) do
    org = ctx.organization.id

    with {:ok, [base | repeats]} <- BookingSeries.requests(ctx.branch, req, form) do
      cond do
        ctx.visit || reservation ->
          with {:ok, [id]} <- save_base(ctx, key, customer, base, revision, reservation),
               {:ok, _} <- save_repeats(ctx, key, customer, repeats),
               do: {:ok, [id]}

        true ->
          BookingEditor.create(ctx.actor, org, key, customer, [base | repeats])
      end
    end
  end

  defp save_base(ctx, key, customer, req, revision, reservation) do
    cond do
      ctx.visit ->
        BookingEditor.update(
          ctx.actor,
          ctx.organization.id,
          key,
          ctx.visit.id,
          revision,
          customer,
          req
        )

      reservation ->
        Ritmica.Scheduling.BookingReservations.convert(
          ctx.actor,
          ctx.organization.id,
          ctx.branch.id,
          reservation,
          key,
          customer,
          req
        )

      true ->
        BookingEditor.create(ctx.actor, ctx.organization.id, key, customer, [req])
    end
  end

  defp save_repeats(_, _, _, []), do: {:ok, []}

  defp save_repeats(ctx, key, customer, repeats),
    do: BookingEditor.create(ctx.actor, ctx.organization.id, key <> "-repeats", customer, repeats)

  defp series_start_day(form) do
    value = if form["series_day"] in [nil, ""], do: form["day"], else: form["series_day"]

    with value when is_binary(value) <- value,
         {:ok, day} <- Date.from_iso8601(value) do
      day
    else
      _ -> nil
    end
  end

  defp customer_id(ctx, form, key) do
    if form["customer"] in [nil, ""] do
      values =
        if Map.has_key?(form, "first_name"),
          do: CustomerPicker.normalize(form),
          else: CustomerPicker.normalize(Map.put(form, "first_name", form["name"]))

      with {:ok, customer} <-
             CustomerPicker.create_customer(
               ctx.actor,
               ctx.organization.id,
               ctx.branch.id,
               values,
               key
             ),
           do: {:ok, customer.id}
    else
      positive_id(form["customer"])
    end
  end

  defp status_atom(value) do
    if Enum.any?(statuses(), &(elem(&1, 0) == value)),
      do: {:ok, String.to_existing_atom(value)},
      else: {:error, :invalid_input}
  end

  defp put_form(socket, field, value),
    do: assign(socket, form: Map.put(socket.assigns.form, field, value))

  defp number(value) do
    case Integer.parse(to_string(value)) do
      {n, ""} -> n
      _ -> -1
    end
  end

  defp rows({:ok, list}), do: list
  defp rows(_), do: []

  defp duration_label(n) when n < 60, do: gettext("%{minutes} мин", minutes: n)
  defp duration_label(n) when rem(n, 60) == 0, do: gettext("%{hours} ч", hours: div(n, 60))

  defp duration_label(n),
    do: gettext("%{hours} ч %{minutes} мин", hours: div(n, 60), minutes: rem(n, 60))

  defp sync_end(form) do
    with {:ok, start} <- time(form["time"]), {:ok, n} <- positive_id(form["duration"]) do
      Map.put(form, "end", Calendar.strftime(Time.add(start, n, :minute), "%H:%M"))
    else
      _ -> form
    end
  end

  defp duration_from_end(form) do
    with {:ok, start} <- time(form["time"]), {:ok, stop} <- time(form["end"]) do
      mins = Integer.mod(Time.diff(stop, start, :minute), 1440)
      Map.put(form, "duration", to_string(mins))
    else
      _ -> form
    end
  end

  defp set_service_time(form, services) do
    case Enum.find(services, &(to_string(&1.id) == form["service"])) do
      nil ->
        form

      s ->
        form
        |> Map.put("duration", to_string(s.duration_minutes))
        |> Map.put("buffer", to_string(s.buffer_after_minutes))
        |> sync_end()
    end
  end

  defp reset(socket, mode) do
    %{context: ctx, initial: initial} = socket.assigns
    v = ctx.visit
    local = if v, do: local_input(v.starts_at, ctx.branch), else: initial["local"]
    {day, start} = parse_local(local, ctx.day)
    fields = (v && Map.get(v, :editor_fields)) || %{}
    client = (v && v.customer) || %{}

    form = %{
      "day" => to_string(day),
      "time" => Calendar.strftime(start, "%H:%M"),
      "duration" =>
        to_string(
          if(v,
            do: DateTime.diff(v.ends_at, v.starts_at, :minute),
            else: number(initial["duration"] || "60")
          )
        ),
      "performer" =>
        if(v,
          do: to_string(v.performer.id),
          else: initial_performer(initial["performer"], people(ctx))
        ),
      "service" => if(v, do: to_string(v.service_id), else: initial["service"]),
      "space_id" => if(v, do: v.space_id && to_string(v.space_id), else: initial["space_id"]),
      "customer" => v && to_string(client.id),
      "customer_query" => "",
      "name" => client[:name],
      "phone" => client[:phone],
      "email" => client[:email] || (v && verified_email(ctx, client.id)),
      "comment" => v && v.comment,
      "status" => to_string((v && v.attendance) || :waiting),
      "buffer" => to_string((v && Map.get(v, :buffer_after_minutes)) || initial["buffer"] || 0),
      "color" => fields["color"] || "default",
      "categories" => fields["categories"] || [],
      "visitor_name" => fields["visitor_name"],
      "other" => to_string(fields["visitor_name"] not in [nil, ""]),
      "confirmation" => to_string(Map.get(fields, "confirmation", true)),
      "mail_hours" => to_string(fields["email_reminder_hours"] || 12),
      "other_hours" => to_string(fields["other_reminder_hours"] || 1)
    }

    form = if mode == "break", do: Map.put(form, "duration", "30"), else: form

    assign(socket,
      mode: mode,
      form: sync_end(form),
      key: Workplace.random_token(),
      error: nil,
      error_field: nil,
      panel: "services",
      revision: v && v.revision,
      pins: [],
      creating_customer?: false,
      focus_customer_search?: false,
      customer_errors: %{},
      matches: nil,
      deleting: false,
      consent: v && consent?(ctx, client.id),
      history:
        if(v, do: rows(Journal.editor_history(ctx.actor, ctx.organization.id, v.id)), else: []),
      templates:
        if(mode == "book",
          do: rows(BookingSeries.templates(ctx.actor, ctx.organization.id, ctx.branch.id)),
          else: []
        ),
      categories:
        if(mode == "book",
          do: rows(BookingEditor.categories(ctx.actor, ctx.organization.id)),
          else: []
        ),
      service_categories:
        rows(Catalog.branch_categories(ctx.actor, ctx.organization.id, ctx.branch.id)),
      spaces: if(mode == "book", do: spaces(ctx), else: []),
      offerings: if(mode == "book", do: offerings(ctx), else: [])
    )
  end

  defp space_row(ctx, form) do
    with {:ok, request} <- request(%{ctx | visit: nil}, form),
         {:ok, duration} <- positive_id(form["duration"]),
         service when not is_nil(service) <-
           Enum.find(ctx.services, &(&1.id == request.service_id)) do
      {:ok,
       Map.merge(request, %{
         ends_at: DateTime.add(request.starts_at, duration, :minute),
         buffer_before_minutes: Map.get(service, :buffer_before_minutes, 0) || 0,
         buffer_after_minutes: max(number(form["buffer"]), 0)
       })}
    end
  end

  defp series_spaces(ctx, form) do
    with {:ok, base} <- space_row(ctx, form),
         {:ok, [_ | [_ | _] = rows]} <- BookingSeries.requests(ctx.branch, base, form) do
      rows =
        Enum.map(
          rows,
          &%{
            &1
            | ends_at: DateTime.add(&1.starts_at, DateTime.diff(base.ends_at, base.starts_at))
          }
        )

      case report_spaces(ctx, rows) do
        {:ok, report} -> report
        _ -> []
      end
    else
      _ -> []
    end
  end

  defp inherited_space?(initial, form) do
    initial["room"] &&
      String.starts_with?(initial["local"], form["day"] <> "T" <> form["time"]) &&
      initial["service"] == form["service"] && initial["performer"] == form["performer"]
  end

  defp initial_performer(id, people) do
    if Enum.any?(people, &(to_string(&1.id) == id)), do: id, else: default_id(people)
  end

  defp lookup(socket) do
    %{context: ctx, form: form} = socket.assigns
    query = form["customer_query"] || ""

    {matches, error} =
      if CustomerPicker.searchable?(query) do
        case CustomerPicker.search(ctx.actor, ctx.organization.id, ctx.branch.id, query) do
          {:ok, matches} -> {matches, nil}
          {:error, _} -> {nil, gettext("Поиск по этим данным недоступен.")}
        end
      else
        {nil, nil}
      end

    socket
    |> assign(matches: matches, error: error, error_field: error && "customer_query")
    |> push_event("appointment:searched", %{field: "customer_query", value: query})
  end

  defp verified_email(ctx, id) do
    case Ritmica.EmailContacts.staff_status(ctx.actor, ctx.organization.id, id) do
      {:ok, %{address: email}} -> email
      _ -> nil
    end
  end

  defp history_snapshot(event, visit) do
    case (event.change || %{})["snapshot"] do
      %{"starts_at" => iso} = data ->
        with {:ok, date, _} <- DateTime.from_iso8601(iso) do
          [
            format_local(date, %{time_zone: visit.timezone}, "%d.%m.%Y %H:%M"),
            data["performer_name"],
            duration_label(data["duration_minutes"]),
            attendance_label(data["attendance"])
          ]
        else
          _ -> []
        end

      _ ->
        []
    end
  end

  defp history_reason(%{reason: "Отмена из журнала"}), do: gettext("Отмена из журнала")
  defp history_reason(%{reason: "Неявка"}), do: gettext("Неявка")
  defp history_reason(%{kind: :rescheduled, reason: "rescheduled"}), do: nil
  defp history_reason(event), do: event.reason

  defp history_value(%{kind: :comment_changed, change: %{"current" => value}}), do: value

  defp history_value(%{kind: :attendance_changed, change: %{"current" => status} = change}) do
    unless change["snapshot"], do: attendance_label(status)
  end

  defp history_value(_event), do: nil

  defp attendance_label("cancelled"), do: gettext("Запись отменена")

  defp attendance_label(key),
    do: Enum.find_value(statuses(), fn {k, label, _} -> if key == k, do: label end)

  defp consent?(ctx, id) do
    email? =
      match?(
        {:ok, %{verified: true}},
        Ritmica.EmailContacts.staff_status(ctx.actor, ctx.organization.id, id)
      )

    email? ||
      case Customers.list_consents(ctx.actor, ctx.organization.id, id) do
        {:ok, entries} ->
          case Enum.find(Enum.reverse(entries), &(&1.purpose == "service_contact")) do
            nil -> false
            entry -> entry.granted
          end

        _ ->
          false
      end
  end

  defp panel_labels,
    do: [
      {"advanced", gettext("Расширенные поля")},
      {"series", gettext("Повторение записи")},
      {"notifications", gettext("Уведомления о визите")},
      {"history", gettext("История изменений")}
    ]

  defp statuses do
    [
      {"waiting", gettext("Ожидание"), "clock"},
      {"arrived", gettext("Пришёл"), "users-round"},
      {"no_show", gettext("Не пришёл"), "x"},
      {"acknowledged", gettext("Подтвердил"), "list-checks"}
    ]
  end

  defp advanced_keys, do: @advanced

  defp hour_options,
    do:
      Enum.map(0..72, &{if(&1 == 0, do: gettext("Отключено"), else: duration_label(&1 * 60)), &1})

  defp minute_options(value, range) do
    values = Enum.to_list(range)

    values =
      if number(value) > 0, do: Enum.sort(Enum.uniq([number(value) | values])), else: values

    Enum.map(values, &{duration_label(&1), &1})
  end

  defp history_label(kind),
    do:
      Map.get(
        %{
          confirmed: gettext("Создание"),
          attendance_corrected: gettext("Результат посещения исправлен"),
          refund_started: gettext("Возврат начат"),
          refund_completed: gettext("Возврат выполнен"),
          details_changed: gettext("Изменение записи"),
          rescheduled: gettext("Перенос"),
          attendance_changed: gettext("Смена статуса"),
          comment_changed: gettext("Комментарий"),
          no_show: gettext("Неявка"),
          cancelled: gettext("Отмена"),
          completed: gettext("Завершение")
        },
        kind,
        gettext("Изменение")
      )

  defp glyph(assigns) do
    ~H"""
    <svg aria-hidden="true" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><use href={"/work-assets/vendor/lucide.svg#" <> @name} /></svg>
    """
  end

  defp advanced_field(assigns) do
    ~H"""
    <div class="appointment-advanced-field">
      <div class="appointment-stack">
        <.field :if={@field == "comment"} type="textarea" name="entry[comment]" label={gettext("Комментарий к записи")} maxlength="5000" value={@form["comment"]} />
        <div :if={@field == "categories"} class="appointment-stack">
          <strong>{gettext("Категории записи")}</strong>
          <input type="hidden" name="entry[categories][]" value="" />
          <label :for={name <- @categories}><RitmicaWeb.WorkplaceControls.checkbox name="entry[categories][]" value={name} checked={name in List.wrap(@form["categories"])} /> {name}</label>
          <.field :if={@shared_settings?} label={gettext("Новая категория")} name="entry[category_name]" maxlength="80" value={@form["category_name"]} />
          <SaladUI.Button.button :if={@shared_settings?} type="button" class="work-button work-outline" phx-click="add-category" phx-target={@target}>{gettext("Добавить категорию")}</SaladUI.Button.button>
        </div>
        <div :if={@field == "color"} class="appointment-stack">
          <.field type="select" name="entry[color]" label={gettext("Цвет записи")} value={@form["color"]}
            options={[{gettext("По умолчанию"),"default"},{gettext("Светло-бирюзовый"),"#9bded7"},{gettext("Розовый"),"#e7b4cb"},{gettext("Голубой"),"#9fbff3"},{gettext("Песочный"),"#ecd8a7"},{gettext("Сиреневый"),"#c7b4e8"}]} />
          <RitmicaWeb.Disclosure.section :if={@form["color"] == "default"} class="appointment-help">
            <:title>{gettext("Цвет задан по правилу окрашивания")}</:title>
            <small>{case @color_mode do
              "performer" -> gettext("По сотруднику")
              "service" -> gettext("По услуге")
              _ -> gettext("По статусу")
            end}</small>
          </RitmicaWeb.Disclosure.section>
        </div>
      </div>
      <SaladUI.Button.button type="button" class="work-button appointment-pin" aria-label={if @pinned, do: gettext("Открепить поле"), else: gettext("Закрепить поле")}
        aria-pressed={@pinned} phx-click="pin" phx-target={@target} phx-value-field={@field}><.glyph name="pin"/></SaladUI.Button.button>
    </div>
    """
  end

  defp offerings(ctx) do
    case Catalog.list_offerings(ctx.actor, ctx.organization.id, ctx.branch.id) do
      {:ok, rows} -> rows
      _ -> []
    end
  end

  defp booking_services(assigns) do
    %{services: catalog, visit: visit} = assigns.context

    services =
      for service <- catalog,
          service.service_type != "group" || (visit && service.id == visit.service_id),
          into: %{},
          do: {service.id, service}

    staff = assigns.form["performer"]

    assigns.offerings
    |> Enum.filter(&(staff in [nil, ""] || to_string(&1.performer_id) == staff))
    |> Enum.uniq_by(& &1.service_id)
    |> Enum.flat_map(fn offer ->
      case services[offer.service_id] do
        nil ->
          []

        service ->
          [
            %{
              id: service.id,
              category_id: service.category_id,
              name: service.name,
              duration: duration_label(service.duration_minutes),
              price: booking_price(offer.price_minor, offer.currency)
            }
          ]
      end
    end)
    |> Enum.sort_by(& &1.name)
  end

  defp can_create_customer?(ctx), do: Permissions.available?(ctx.organization, :create_customer)

  defp execute("break", form, ctx, key) do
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
      {:ok, nil, gettext("Перерыв добавлен. Интервал закрыт для записи.")}
    end
  end
end

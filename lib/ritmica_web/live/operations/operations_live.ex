defmodule RitmicaWeb.OperationsLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, initials: 1, options: 1]

  alias Ritmica.{
    Audit,
    Catalog,
    CRM,
    Customers,
    DataExchange,
    EmailContacts,
    Notes,
    Notifications
  }

  alias Ritmica.{Organizations, Scheduling, SlotPost, Waitlist, Workplace}
  alias Ritmica.Channels.SMSAero
  alias Ritmica.Scheduling.{Calendar, Journal}
  alias RitmicaWeb.{AdminFields, GrowthLive}

  @sections [
    {:clients, "Клиенты"},
    {:waitlist, "Лист ожидания"},
    {:windows, "Свободные окна"},
    {:notifications, "Служебные уведомления"},
    {:audit, "История операций"}
  ]
  @events [
    {:confirmed, "Подтверждение"},
    {:reminder, "Напоминание"},
    {:rescheduled, "Перенос"},
    {:cancelled, "Отмена"},
    {:refund_started, "Возврат начат"},
    {:refund_completed, "Возврат завершён"}
  ]
  @channels [push: "Push", sms: "SMS", email: "Email"]
  @states [
    pending: "В очереди",
    sending: "Отправляется",
    accepted: "Принято провайдером",
    delivered: "Доставлено",
    skipped: "Пропущено",
    failed: "Ошибка",
    unknown: "Результат неизвестен"
  ]
  @post_templates [classic: "Светлый", high_contrast: "Тёмный"]
  @first_cursor 9_223_372_036_854_775_807

  def sections(nil), do: []

  def sections(org) do
    Enum.filter(@sections, fn
      {:clients, _} ->
        true

      {name, _} when name in [:waitlist, :windows] ->
        manager?(org)

      {:notifications, _} ->
        org.role == :owner or (org.role == :admin and org.manage_notifications)

      {:audit, _} ->
        org.role == :owner
    end)
  end

  def path(org, section, branch, params \\ %{}) do
    query = if branch, do: Map.put(params, "branch", branch), else: params
    base = "/admin/organizations/#{org}/operations/#{section}"
    if map_size(query) == 0, do: base, else: base <> "?" <> URI.encode_query(query)
  end

  @impl true
  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(
       data: nil,
       notice: nil,
       stale_client?: false,
       next_notice: nil,
       errors: %{},
       draft: %{},
       form_key: Ecto.UUID.generate(),
       filters: %{},
       search: "",
       cursor: nil,
       slots: [],
       searched?: false,
       template: :classic,
       selection: [],
       post: nil,
       export: nil
     )
     |> allow_upload(:workbook, accept: ~w(.xlsx), max_entries: 1, max_file_size: 2_000_000)}
  end

  @impl true
  def handle_params(params, _, socket) do
    same_scope? =
      Map.take(socket.assigns[:params] || %{}, ~w(org section branch)) ==
        Map.take(params, ~w(org section branch))

    socket =
      if same_scope?,
        do: socket,
        else:
          socket
          |> discard_uploads()
          |> assign(search: "", filters: %{}, cursor: nil, export: nil)

    {:noreply,
     socket
     |> assign(
       params: params,
       notice: socket.assigns.next_notice,
       stale_client?: false,
       next_notice: nil,
       errors: %{},
       draft: window_filters(params),
       form_key: Ecto.UUID.generate(),
       slots: [],
       searched?: false,
       template: :classic,
       selection: [],
       post: nil
     )
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket) do
    {:noreply,
     socket
     |> assign(
       slots: [],
       searched?: false,
       selection: [],
       post: nil,
       draft: %{},
       errors: %{},
       export: nil
     )
     |> refresh()}
  end

  @impl true
  def handle_event(event, params, socket) do
    cond do
      not authenticated?(socket) -> {:noreply, redirect(socket, to: "/admin/sign-in")}
      event == "retry" -> {:noreply, refresh(socket)}
      is_nil(socket.assigns.data) -> {:noreply, refresh(socket)}
      true -> {:noreply, command(event, params, socket)}
    end
  end

  defp discard_uploads(socket) do
    Enum.reduce(socket.assigns.uploads.workbook.entries, socket, fn entry, acc ->
      cancel_upload(acc, :workbook, entry.ref)
    end)
  end

  defp authenticated?(socket) do
    %{actor: actor, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, "staff"))
  end

  defp refresh(socket) do
    if authenticated?(socket) do
      case load(socket.assigns) do
        {:ok, data} -> assign(socket, data: data)
        {:error, reason} -> assign(socket, data: nil, notice: message(reason))
      end
    else
      redirect(assign(socket, data: nil), to: "/admin/sign-in")
    end
  rescue
    DBConnection.ConnectionError -> assign(socket, data: nil, notice: message(:offline))
  end

  defp load(%{actor: actor, params: params} = assigns) do
    org_id = id(params["org"])

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id)),
         {section, title} <-
           Enum.find(available_sections(org), &(to_string(elem(&1, 0)) == params["section"])),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         {:ok, branch} <- select_branch(branches, params["branch"]),
         data = %{org: org, section: section, title: title, branches: branches, branch: branch},
         {:ok, details} <- load_section(data, assigns) do
      {:ok, Map.merge(data, details)}
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  defp available_sections(org) do
    sections(org) ++ if manager?(org), do: [{:visit_exchange, "Обмен визитов с Excel"}], else: []
  end

  defp select_branch([branch | _], nil), do: {:ok, branch}

  defp select_branch(branches, raw) do
    case Enum.find(branches, &(&1.id == id(raw))) do
      nil -> {:error, :branch_missing}
      branch -> {:ok, branch}
    end
  end

  defp load_section(%{section: :clients} = data, %{params: %{"exchange" => "1"}} = assigns) do
    load_exchange(data, assigns, :customers)
  end

  defp load_section(%{section: :visit_exchange} = data, assigns),
    do: load_exchange(data, assigns, :bookings)

  defp load_section(%{section: :clients} = data, %{params: %{"client" => raw}} = assigns) do
    %{actor: actor, params: params} = assigns
    %{org: org, branch: branch} = data
    customer_id = id(raw)

    with {:ok, %{branch_id: branch_id} = customer} when branch_id == branch.id <-
           Customers.get(actor, org.id, customer_id),
         {:ok, people} <- Journal.performers(actor, org.id, branch.id),
         {:ok, page} <-
           Journal.customer_visits(
             actor,
             org.id,
             customer_id,
             id(params["before"]) || @first_cursor
           ),
         {:ok, notes} <- Notes.customer_notes(actor, org.id, customer_id),
         {:ok, consents} <- customer_consents(actor, org, customer) do
      email =
        case EmailContacts.staff_status(actor, org.id, customer_id) do
          {:ok, contact} -> contact
          _ -> nil
        end

      {:ok,
       %{
         client: customer,
         people: people,
         visits: page,
         notes: notes,
         consents: consents,
         email: email,
         loyalty: client_loyalty(actor, org, customer, params)
       }}
    else
      {:ok, _} -> {:error, :not_found}
      error -> error
    end
  end

  defp load_section(%{section: :clients} = data, assigns) do
    %{org: org, branch: branch} = data

    with {:ok, page} <- customers(data, assigns.actor, assigns.search, assigns.cursor),
         {:ok, people} <- Journal.performers(assigns.actor, org.id, branch.id) do
      {:ok,
       %{
         page: page,
         people: people,
         exchange?: DataExchange.permitted?(assigns.actor, org.id, branch.id, :customers)
       }}
    end
  end

  defp load_section(%{section: :waitlist} = data, assigns) do
    %{org: org, branch: branch} = data
    %{actor: actor, params: params} = assigns

    with {:ok, entries} <- Waitlist.overview(actor, org.id, branch.id),
         {:ok, deliveries} <- Waitlist.sms_deliveries(actor, org.id, branch.id),
         {:ok, catalog} <- catalog(data, actor),
         {:ok, page} <- customers(data, actor, assigns.search, nil) do
      selected = Enum.find(entries, &(&1.id == id(params["entry"])))
      recipient = if selected, do: Waitlist.sms_recipient(actor, org.id, selected.id)

      {:ok,
       Map.merge(catalog, %{
         entries: entries,
         entry: selected,
         recipient: recipient,
         deliveries: Map.new(Enum.reverse(deliveries), &{&1.entry_id, &1}),
         page: page
       })}
    end
  end

  defp load_section(%{section: :windows} = data, assigns), do: catalog(data, assigns.actor)

  defp load_section(%{section: :notifications, org: org, branch: branch} = data, assigns) do
    actor = assigns.actor
    filters = delivery_filters(assigns.filters, branch)

    with {:ok, rules} <- Notifications.list_rules(actor, org.id),
         {:ok, transport} <- Notifications.email_transport_status(actor, org.id),
         {:ok, deliveries} <- Notifications.delivery_overview(actor, org.id, filters),
         {:ok, wait_sms} <- wait_deliveries(actor, org.id, data.branch.id, filters) do
      events =
        Enum.reject(@events, fn {event, _} ->
          event in [:refund_started, :refund_completed] and :payments not in org.enabled_blocks
        end)

      {:ok,
       %{
         rules: Map.new(rules, &{{&1.event, &1.channel}, &1}),
         delivery: deliveries,
         wait_sms: wait_sms,
         events: events,
         email_transport: transport,
         sms?: SMSAero.configured?(org.id)
       }}
    end
  end

  defp load_section(%{section: :audit, org: org, branches: branches}, assigns) do
    raw = assigns.filters

    branch_id = id(raw["branch"])
    branch_id = if Enum.any?(branches, &(&1.id == branch_id)), do: branch_id

    filters =
      period(raw)
      |> put_filter(:branch, branch_id)
      |> put_filter(:actor, id(raw["actor"]))
      |> put_filter(:action, text_filter(raw["action"], 100))

    with {:ok, page} <- Audit.overview(assigns.actor, org.id, filters, assigns.cursor) do
      {:ok, %{audit: page}}
    end
  end

  defp customers(%{org: org, branch: branch}, actor, term, cursor) do
    criterion = if contacts?(org) and phone_query?(term), do: :phone, else: :name

    case Customers.search(actor, org.id, branch.id, {criterion, term}, 30, cursor || 0) do
      {:error, :invalid_phone} -> {:ok, %{rows: [], next: nil}}
      result -> result
    end
  end

  defp phone_query?(term), do: Regex.match?(~r/^\+?[0-9][0-9 ().-]*$/u, term)

  defp catalog(%{org: org, branch: branch}, actor) do
    with {:ok, services} <- Catalog.branch_services(actor, org.id, branch.id),
         {:ok, people} <- Journal.performers(actor, org.id, branch.id) do
      {:ok, %{services: services, people: people}}
    end
  end

  defp load_exchange(%{org: org, branch: branch} = data, assigns, kind) do
    if DataExchange.permitted?(assigns.actor, org.id, branch.id, kind) do
      result =
        case id(assigns.params["operation"]) do
          nil ->
            nil

          operation ->
            DataExchange.import_result(assigns.actor, org.id, operation, branch.id, kind)
        end

      {:ok,
       %{
         exchange_kind: kind,
         result: result,
         operation: id(assigns.params["operation"]),
         journal_return: journal_return(data, assigns.params)
       }}
    else
      {:error, :forbidden}
    end
  end

  defp customer_consents(actor, org, customer) do
    if contacts?(org), do: Customers.list_consents(actor, org.id, customer.id), else: {:ok, []}
  end

  defp command("search", %{"query" => term}, %{assigns: %{data: %{section: section}}} = socket)
       when section in [:clients, :waitlist] and is_binary(term) and byte_size(term) <= 640 do
    if String.valid?(term) and not String.contains?(term, <<0>>) do
      socket |> assign(search: String.trim(term), cursor: nil, notice: nil) |> refresh()
    else
      failure(socket, {:error, :invalid_selection})
    end
  end

  defp command("page", %{"cursor" => cursor}, %{assigns: %{data: %{section: :audit}}} = socket) do
    socket |> assign(cursor: parse_audit_cursor(cursor), notice: nil) |> refresh()
  end

  defp command("page", %{"cursor" => cursor}, socket) do
    socket |> assign(cursor: id(cursor), notice: nil) |> refresh()
  end

  defp command("filter", filters, socket) do
    filters = Map.take(filters, ~w(branch actor action from to event channel status))
    socket |> assign(filters: filters, cursor: nil, notice: nil) |> refresh()
  end

  defp command(
         "save-client",
         params,
         %{assigns: %{actor: actor, data: %{section: :clients} = data}} = socket
       ) do
    %{org: org, branch: branch} = data
    attrs = Map.take(params, ~w(name phone performer_id))

    result =
      case data[:client] do
        nil ->
          Customers.create(actor, org.id, branch.id, attrs, params["key"])

        client ->
          Customers.update(actor, org.id, client.id, attrs, client.updated_at, params["key"])
      end

    case result do
      {:ok, client} ->
        socket
        |> push_event("admin:saved", %{id: "customer-editor"})
        |> assign(next_notice: "Клиент сохранён.")
        |> push_patch(to: path(org.id, :clients, branch.id, %{"client" => client.id}))

      {:error, :stale_customer} = error ->
        socket
        |> failure(error, attrs)
        |> assign(stale_client?: true, form_key: Ecto.UUID.generate())
        |> refresh()

      error ->
        socket |> failure(error, attrs) |> push_event("admin:invalid", %{id: "customer-editor"})
    end
  end

  defp command(
         "save-note",
         %{"body" => body, "key" => key},
         %{assigns: %{actor: actor, data: %{client: client, org: org}}} = socket
       ) do
    result = Notes.create_customer_note(actor, org.id, client.id, body, key)
    complete(socket, result, "Заметка сохранена.", %{"body" => body}, "customer-note")
  end

  defp command(
         "classify-customer",
         %{"stage" => stage, "category" => raw} = params,
         %{assigns: %{actor: actor, data: %{client: client, org: org}}} = socket
       ) do
    category = id(raw)

    result =
      if Enum.any?(GrowthLive.stages(), fn {_, key} -> key == stage end) and
           (raw == "" or is_integer(category)) do
        CRM.classify(actor, org.id, client.id, category, stage)
      else
        {:error, :invalid_input}
      end

    complete(socket, result, "Категория и этап сохранены.", params, "customer-classification")
  end

  defp command(
         "save-consent",
         params,
         %{assigns: %{actor: actor, data: %{client: client, org: org}}} = socket
       ) do
    result =
      Customers.record_contact_consent(
        actor,
        org.id,
        client.id,
        Map.take(params, ~w(purpose policy_version granted))
      )

    complete(socket, result, "Согласие записано.", params, "customer-consent")
  end

  defp command(
         "add-entry",
         params,
         %{assigns: %{actor: actor, data: %{section: :waitlist, org: org, branch: branch}}} =
           socket
       ) do
    attrs = Map.take(params, ~w(customer_id service_id performer_id from_date to_date))
    result = Waitlist.add(actor, org.id, Map.put(attrs, "branch_id", branch.id), params["key"])
    complete(socket, result, "Запрос добавлен.", attrs, "wait-entry-form")
  end

  defp command(
         "close-entry",
         _,
         %{assigns: %{actor: actor, data: %{entry: %{id: entry}, org: org, branch: branch}}} =
           socket
       ) do
    case Waitlist.close(actor, org.id, entry) do
      {:ok, _} ->
        socket
        |> assign(next_notice: "Запрос закрыт.")
        |> push_patch(to: path(org.id, :waitlist, branch.id))

      error ->
        failure(socket, error)
    end
  end

  defp command(
         "find-entry-slots",
         %{"day" => raw_day},
         %{assigns: %{data: %{entry: %{} = entry} = data}} = socket
       ) do
    with {:ok, day} <- date(raw_day),
         true <-
           Date.compare(day, entry.from_date) != :lt and Date.compare(day, entry.to_date) != :gt do
      find_slots(socket, data, day, 1, entry.service_id, entry.performer_id || :any, %{
        "day" => raw_day
      })
    else
      _ -> failure(socket, {:error, :outside_period})
    end
  end

  defp command("find-windows", attrs, %{assigns: %{data: %{section: :windows} = data}} = socket) do
    with {:ok, day} <- date(attrs["day"]),
         service when is_integer(service) <- id(attrs["service_id"]) do
      monday = Date.beginning_of_week(day)
      find_slots(socket, data, monday, 7, service, id(attrs["performer_id"]) || :any, attrs)
    else
      _ -> failure(socket, {:error, :invalid_selection})
    end
  end

  defp command(
         "invite-sms",
         %{"slot" => raw},
         %{assigns: %{actor: actor, data: %{entry: %{} = entry, org: org}, slots: slots}} = socket
       ) do
    case slot_at(slots, raw) do
      %{performer_id: performer, starts_at: time} ->
        case Waitlist.invite_sms(actor, org.id, entry.id, performer, time) do
          {:ok, _} -> socket |> assign(notice: "Приглашение поставлено в очередь.") |> refresh()
          error -> slot_failure(socket, error)
        end

      nil ->
        failure(socket, {:error, :invalid_selection})
    end
  end

  defp command("select-windows", params, %{assigns: %{data: %{section: :windows}}} = socket) do
    assign(socket, selection: selected_slots(params), template: post_template(params), post: nil)
  end

  defp command(
         "create-post",
         params,
         %{
           assigns: %{
             actor: actor,
             data: %{section: :windows, org: org, branch: branch},
             slots: slots
           }
         } = socket
       ) do
    picks = selected_slots(params)
    selected = Enum.map(picks, &slot_at(slots, &1))

    if length(selected) in 1..20 and Enum.all?(selected, &is_map/1) do
      payload = Enum.map(selected, &Map.put(&1, :branch_id, branch.id))

      case SlotPost.create(actor, org.id, payload, post_template(params)) do
        {:ok, post} -> assign(socket, post: post, selection: picks, notice: nil)
        error -> slot_failure(socket, error)
      end
    else
      failure(socket, {:error, :select_windows})
    end
  end

  defp command("validate-upload", _, socket), do: socket

  defp command(
         "import",
         _,
         %{
           assigns: %{actor: actor, data: %{exchange_kind: kind, org: org, branch: branch} = data}
         } = socket
       ) do
    uploads =
      consume_uploaded_entries(socket, :workbook, fn %{path: path}, _ ->
        {:ok, File.read(path)}
      end)

    with [{:ok, bytes}] <- uploads,
         {:ok, operation} <- DataExchange.import_file(actor, org.id, branch.id, kind, bytes) do
      socket
      |> assign(next_notice: "Операция импорта открыта.")
      |> push_patch(to: exchange_path(data, %{"operation" => operation}))
    else
      {:error, _} = error -> failure(socket, error)
      _ -> failure(socket, {:error, :invalid_workbook})
    end
  end

  defp command(
         "export",
         _,
         %{assigns: %{actor: actor, data: %{exchange_kind: kind, org: org, branch: branch}}} =
           socket
       ) do
    case DataExchange.prepare_export(actor, org.id, branch.id, kind) do
      {:ok, file} -> assign(socket, export: file, notice: "Файл готов.")
      error -> failure(socket, error)
    end
  end

  defp command(
         "save-rules",
         %{"event" => event} = params,
         %{assigns: %{actor: actor, data: %{section: :notifications, events: events, org: org}}} =
           socket
       ) do
    with event when is_atom(event) and not is_nil(event) <- choice(event, events),
         {:ok, lead} <- lead_minutes(event, params),
         {:ok, _} <-
           Notifications.configure_channels(
             actor,
             org.id,
             event,
             Map.take(params, ~w(push sms email)),
             lead
           ) do
      socket |> assign(notice: "Правило сохранено.", draft: %{}) |> refresh()
    else
      {:error, _} = error -> failure(socket, error, params)
      _ -> failure(socket, {:error, :invalid_selection}, params)
    end
  end

  defp command(_, _, socket), do: socket

  defp find_slots(socket, data, day, days, service, performer, draft) do
    %{actor: actor} = socket.assigns
    %{org: org, branch: branch} = data

    result =
      Enum.reduce_while(0..(days - 1), {:ok, []}, fn offset, {:ok, found} ->
        case Scheduling.availability(
               actor,
               org.id,
               branch.id,
               service,
               Date.add(day, offset),
               performer
             ) do
          {:ok, result} -> {:cont, {:ok, [result.slots | found]}}
          error -> {:halt, error}
        end
      end)

    case result do
      {:ok, slots} ->
        assign(socket,
          slots: slots |> Enum.reverse() |> List.flatten(),
          searched?: true,
          selection: [],
          post: nil,
          draft: draft,
          notice: nil,
          errors: %{}
        )

      error ->
        socket
        |> assign(slots: [], searched?: false, selection: [], post: nil)
        |> failure(error, draft)
    end
  end

  defp selected_slots(params) do
    params
    |> Map.get("slots", [])
    |> List.wrap()
    |> Enum.take(21)
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  defp slot_at(slots, raw), do: Enum.find(slots, &(slot_key(&1) == raw))

  defp slot_key(slot),
    do:
      "#{slot.performer_id}:#{slot.service_id}:#{DateTime.to_unix(slot.starts_at, :microsecond)}"

  defp slot_failure(socket, {:error, reason}) when reason in [:not_found, :unavailable] do
    %{draft: draft, data: data} = socket.assigns

    refreshed =
      if data.section == :waitlist,
        do: command("find-entry-slots", draft, socket),
        else: command("find-windows", draft, socket)

    assign(refreshed, notice: "Окно уже занято или недоступно. Выберите другое время.")
  end

  defp slot_failure(socket, error), do: failure(socket, error)

  defp complete(socket, {:ok, _}, notice, _draft, form) do
    socket
    |> assign(notice: notice, draft: %{}, errors: %{}, form_key: Ecto.UUID.generate())
    |> push_event("admin:saved", %{id: form, reset: true})
    |> refresh()
  end

  defp complete(socket, error, _notice, draft, form),
    do: socket |> failure(error, draft) |> push_event("admin:invalid", %{id: form})

  defp failure(socket, {:error, reason} = error, draft \\ nil) do
    assign(socket,
      notice: message(reason),
      errors: AdminFields.errors(error),
      draft: draft || socket.assigns.draft
    )
  end

  defp contacts?(%{role: :owner}), do: true
  defp contacts?(org), do: org.view_contacts
  defp manager?(org), do: org.role in [:admin, :owner]
  defp today(branch), do: Calendar.local_date(DateTime.utc_now(), branch)

  defp date(raw) when is_binary(raw) and byte_size(raw) == 10 do
    case Date.from_iso8601(raw) do
      {:ok, %{year: year}} = value when year in 1900..9998 -> value
      _ -> {:error, :invalid_date}
    end
  end

  defp date(_), do: {:error, :invalid_date}

  defp lead_minutes(:reminder, %{"hours" => raw}) do
    case Integer.parse(if is_binary(raw), do: raw, else: "") do
      {hours, ""} when hours in 0..720 -> {:ok, hours * 60}
      _ -> {:error, :invalid_hours}
    end
  end

  defp lead_minutes(_, _), do: {:ok, 1440}

  defp delivery_filters(raw, branch) do
    period(raw)
    |> Map.put(:branch, branch.id)
    |> put_filter(:channel, choice(raw["channel"], @channels))
    |> put_filter(:event, choice(raw["event"], @events ++ [waitlist: "Приглашение из очереди"]))
    |> put_filter(:status, choice(raw["status"], @states))
  end

  defp wait_deliveries(actor, org, branch, filters) do
    if filters[:event] in [nil, :waitlist] and filters[:channel] in [nil, :sms],
      do: Waitlist.sms_deliveries(actor, org, branch, filters),
      else: {:ok, []}
  end

  defp period(raw) do
    %{}
    |> put_filter(:from, utc_date(raw["from"], 0))
    |> put_filter(:until, utc_date(raw["to"], 1))
  end

  defp utc_date(raw, offset) do
    case date(raw) do
      {:ok, date} -> DateTime.new!(Date.add(date, offset), ~T[00:00:00], "Etc/UTC")
      _ -> nil
    end
  end

  defp text_filter(raw, max)
       when is_binary(raw) and byte_size(raw) >= 1 and byte_size(raw) <= max do
    if String.valid?(raw) and not String.contains?(raw, <<0>>), do: String.trim(raw)
  end

  defp text_filter(_, _), do: nil
  defp put_filter(map, _, nil), do: map
  defp put_filter(map, key, value), do: Map.put(map, key, value)

  defp choice(raw, options),
    do: Enum.find_value(options, fn {key, _} -> if to_string(key) == raw, do: key end)

  defp post_templates, do: @post_templates
  defp post_template(params), do: choice(params["template"], @post_templates) || :classic

  defp choices(options), do: Enum.map(options, fn {key, label} -> {label, key} end)

  defp exchange_path(data, params) do
    params =
      if data.exchange_kind == :customers,
        do: Map.put(params, "exchange", "1"),
        else:
          Map.merge(
            Map.new(URI.query_decoder(URI.parse(data.journal_return).query || "")),
            params
          )

    path(data.org.id, data.section, data.branch.id, params)
  end

  defp window_filters(%{"section" => "windows"} = params) do
    %{
      "day" => params["day"],
      "service_id" => id(params["service"]),
      "performer_id" => id(params["performer"])
    }
  end

  defp window_filters(_), do: %{}

  defp journal_return(data, params) do
    query =
      params
      |> Map.take(~w(day view staff service status payment_status color performer))
      |> Enum.filter(fn {_, value} -> is_binary(value) end)
      |> URI.encode_query()

    "/admin/organizations/#{data.org.id}/branches/#{data.branch.id}/journal" <>
      if(query == "", do: "", else: "?" <> query)
  end

  defp time(value, zone),
    do: value |> DateTime.shift_zone!(zone) |> Elixir.Calendar.strftime("%d.%m.%Y %H:%M")

  defp state(value) do
    Enum.find_value(@states, fn {key, label} ->
      if to_string(key) == to_string(value), do: label
    end) ||
      case value do
        "unavailable" -> "Окно или форма недоступны"
        "channel_unavailable" -> "SMS-канал недоступен"
        "forbidden" -> "Доступ отозван"
        "recipient_changed" -> "Телефон клиента изменился"
        _ -> "Состояние не определено"
      end
  end

  defp booking_status(%{status: status, attendance: attendance, payment_hold: hold}) do
    case {status, attendance, hold} do
      {:confirmed, _, true} -> "Ожидает оплаты"
      {:confirmed, :arrived, _} -> "Пришёл"
      {:confirmed, :acknowledged, _} -> "Подтвердил"
      {:confirmed, _, _} -> "Подтверждён"
      {:cancelled, _, _} -> "Отменён"
      {:completed, _, _} -> "Завершён"
      {:no_show, _, _} -> "Неявка"
      _ -> to_string(status)
    end
  end

  defp client_form(assigns) do
    ~H"""
    <% client = @data[:client] %>
    <form id="customer-editor" data-admin-editor phx-submit="save-client" class="work-card admin-card admin-stack">
      <input type="hidden" name="key" value={@form_key} />
      <h3>{if client, do: "Изменить клиента", else: "Добавить клиента"}</h3>
      <.field name="name" label="Имя" maxlength="160" required value={Map.get(@draft, "name", client && client.name)} error={@errors["name"]} />
      <.field :if={is_nil(client) || contacts?(@data.org)} name="phone" label="Телефон" type="tel" required maxlength="35" placeholder="+7 900 123-45-67" value={Map.get(@draft, "phone", client && client.phone)} error={@errors["phone"]} />
      <.field name="performer_id" label="Исполнитель" type="select" options={[{"Без назначения", ""} | options(@data.people)]} value={Map.get(@draft, "performer_id", client && client.performer_id)} error={@errors["performer_id"]} />
      <div class="admin-actions">
        <SaladUI.Button.button class="work-button work-primary">Сохранить</SaladUI.Button.button>
        <.link patch={path(@data.org.id, :clients, @data.branch.id, if(client, do: %{"client" => client.id}, else: %{}))} class="work-button work-outline">Отмена</.link>
      </div>
    </form>
    """
  end

  defp import_result(assigns) do
    ~H"""
    <div id="import-result" class="admin-stack">
      <h3>Импорт №{@operation}</h3>
      <p :if={match?({:error, _}, @result)}>{message(elem(@result, 1))}</p>
      <p :if={match?({:ok, %{"status" => "pending"}}, @result)}>Импорт обрабатывается.</p>
      <p :if={match?({:ok, %{"status" => "invalid_workbook"}}, @result)}>
        Проверьте формат, имена колонок и допустимое количество строк.
      </p>
      <div :if={rows = result_rows(@result)} class="ops-table">
        <p>Успешно: {Enum.count(rows, fn {_, result} -> Map.has_key?(result, "id") end)} · С ошибками: {Enum.count(rows, fn {_, result} -> Map.has_key?(result, "error") end)}</p>
        <SaladUI.Table.table :if={rows != []}>
          <thead><tr><th>Строка</th><th>Результат</th><th>Причина</th></tr></thead>
          <tbody>
            <tr :for={{number, result} <- rows}>
              <td>{number}</td>
              <td>{if result["id"], do: "Создано №#{result["id"]}", else: "Ошибка"}</td>
              <td>{import_error(result["error"])}</td>
            </tr>
          </tbody>
        </SaladUI.Table.table>
      </div>
      <SaladUI.Button.button variant="outline" phx-click="retry" class="work-button work-outline">Обновить состояние</SaladUI.Button.button>
    </div>
    """
  end

  defp result_rows({:ok, %{"rows" => rows}}),
    do: Enum.sort_by(rows, fn {num, _} -> String.to_integer(num) end)

  defp result_rows(_), do: nil

  defp import_error(nil), do: "—"
  defp import_error("validation"), do: "Ошибка проверки полей"
  defp import_error("invalid_phone"), do: "Введите корректный телефон"
  defp import_error("invalid_row"), do: "Проверьте обязательные поля и формат данных"
  defp import_error("not_found"), do: "Объект недоступен в выбранном филиале"
  defp import_error("unavailable"), do: "Время недоступно"
  defp import_error(value), do: value

  defp upload_message(:too_large), do: "Размер файла превышает 2 МБ."
  defp upload_message(:not_accepted), do: "Выберите файл .xlsx."
  defp upload_message(:too_many_files), do: "Загрузите один файл."

  defp import_columns(:customers), do: "Колонки: name, phone"

  defp import_columns(:bookings),
    do: "Колонки: customer_id, service_id, performer_id, starts_at, session_id"

  defp export_description(:customers), do: "Клиентская база с контактами"
  defp export_description(:bookings), do: "Визиты со статусами и идентификаторами"

  defp image_url(post), do: "data:#{post.media_type};base64," <> Base.encode64(post.image)

  defp client_loyalty(actor, org, customer, %{"tab" => "loyalty"}) do
    with [_ | _] <- GrowthLive.crm_sections(org),
         {:ok, categories} <- CRM.categories(actor, org.id),
         {:ok, balance} <- CRM.bonus_balance(actor, org.id, customer.id) do
      Map.put(balance, :categories, categories)
    else
      _ -> nil
    end
  end

  defp client_loyalty(_, _, _, _), do: nil

  defp client_tabs(org) do
    [{"visits", "Визиты"}, {"notes", "Заметки"}] ++
      if(contacts?(org), do: [{"contacts", "Контакты и согласия"}], else: []) ++
      if(manager?(org), do: [{"edit", "Данные клиента"}], else: []) ++
      if(GrowthLive.crm_sections(org) != [], do: [{"loyalty", "CRM и бонусы"}], else: [])
  end

  defp client_tab(params), do: params["tab"] || "visits"

  defp customer_options(rows) do
    Enum.map(rows, fn client ->
      label = if client.phone, do: client.name <> " · " <> client.phone, else: client.name
      {label, client.id}
    end)
  end

  defp person_name(people, id) do
    case Enum.find(people, &(&1.id == id)) do
      %{name: name} -> name
      _ -> "—"
    end
  end

  defp consent_label("marketing"), do: "Маркетинг"
  defp consent_label("service_contact"), do: "Сервисные сообщения"
  defp consent_label(purpose), do: purpose

  defp channels, do: @channels
  defp states, do: @states
  defp event_label(event), do: Keyword.get(@events, event, to_string(event))

  defp rule_enabled(rules, event, channel, draft) do
    if draft["event"] == to_string(event),
      do: draft[to_string(channel)] == "on",
      else: match?(%{enabled: true}, rules[{event, channel}])
  end

  defp reminder_hours(rules, draft) do
    rule = Enum.find_value(@channels, fn {channel, _} -> rules[{:reminder, channel}] end)
    draft["hours"] || if(rule, do: div(rule.lead_minutes, 60), else: 24)
  end

  defp delivery_reason("consent_revoked"), do: "Согласие отозвано"
  defp delivery_reason("no_verified_contact"), do: "Нет подтверждённого контакта"
  defp delivery_reason(reason), do: reason

  defp audit_cursor(row),
    do: "#{DateTime.to_unix(row.date, :microsecond)}:#{row.source}:#{row.id}"

  defp parse_audit_cursor(raw) when is_binary(raw) and byte_size(raw) <= 50 do
    with [time, source, number] when source in ["audit", "visit"] <- String.split(raw, ":"),
         {value, ""} <- Integer.parse(time),
         {:ok, date} <- DateTime.from_unix(value, :microsecond),
         event when is_integer(event) <- id(number) do
      {date, source, event}
    else
      _ -> nil
    end
  end

  defp parse_audit_cursor(_), do: nil

  defp audit_label("workplace.staff_login"), do: "Вход в кабинет"
  defp audit_label("visit.confirmed"), do: "Создан визит"
  defp audit_label("visit.comment_changed"), do: "Изменён комментарий к визиту"
  defp audit_label("visit.attendance_changed"), do: "Изменён статус посещения"
  defp audit_label("visit.attendance_corrected"), do: "Исправлен итог посещения"
  defp audit_label("visit.rescheduled"), do: "Визит перенесён"
  defp audit_label("visit.cancelled"), do: "Визит отменён"
  defp audit_label("visit.completed"), do: "Визит завершён"
  defp audit_label("visit.no_show"), do: "Отмечена неявка"
  defp audit_label("xlsx.import_started"), do: "Запущен импорт Excel"
  defp audit_label("xlsx.export_prepared"), do: "Подготовлен экспорт Excel"
  defp audit_label("xlsx.export_downloaded"), do: "Скачана выгрузка Excel"
  defp audit_label("customer.created"), do: "Создан клиент"
  defp audit_label("customer.updated"), do: "Изменена карточка клиента"
  defp audit_label("customer.consent_recorded"), do: "Записано согласие клиента"
  defp audit_label("notification_rule.saved"), do: "Сохранено правило уведомлений"
  defp audit_label(action), do: action

  defp message(:forbidden), do: "Операция недоступна для вашей роли."
  defp message(:not_found), do: "Объект недоступен."
  defp message(:branch_missing), do: "Выберите доступный филиал."
  defp message(:offline), do: "Не удалось загрузить данные. Повторите попытку."
  defp message(:export_too_large), do: "В филиале больше 1000 строк. Файл не подготовлен."
  defp message(:invalid_workbook), do: "Выберите корректный файл .xlsx."
  defp message(:already_imported), do: "Этот файл уже принят от другого пользователя."

  defp message(:stale_customer),
    do: "Карточку изменили в другом окне. Сверьте текущие данные перед сохранением."

  defp message(:outside_period), do: "Выберите день в пределах периода запроса."
  defp message(:select_windows), do: "Выберите от 1 до 20 окон."
  defp message(:invalid_selection), do: "Проверьте выбранные значения и диапазон дат."
  defp message(:invalid_hours), do: "Укажите целое число часов от 0 до 720."
  defp message(:form_unpublished), do: "Для приглашения требуется опубликованная форма записи."
  defp message(:channel_unavailable), do: "SMS-канал или телефон клиента недоступен."
  defp message(%Ecto.Changeset{}), do: "Проверьте выделенные поля."
  defp message(_), do: "Операцию не удалось выполнить. Повторите попытку."
end

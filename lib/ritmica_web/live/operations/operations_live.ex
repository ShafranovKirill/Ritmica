defmodule RitmicaWeb.OperationsLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, initials: 1, options: 1]

  alias Ritmica.{
    Catalog,
    CRM,
    Customers,
    DataExchange,
    Notes
  }

  alias Ritmica.{Organizations, Waitlist, Workplace}
  alias Ritmica.Scheduling.{Calendar, Journal}
  alias RitmicaWeb.{AdminFields, GrowthLive, JournalPaths}

  alias RitmicaWeb.OperationsLive.{
    AuditRegistry,
    Availability,
    CustomerCard,
    CustomerEditor,
    DeliveryRegistry,
    Exchange,
    RegistryFilters
  }

  import DeliveryRegistry, only: [state: 1]

  defp localized_sections(),
    do: [
      {:clients, gettext("Клиенты")},
      {:waitlist, gettext("Лист ожидания")},
      {:notifications, gettext("Служебные уведомления")},
      {:audit, gettext("История операций")}
    ]

  def sections(nil), do: []

  def sections(org) do
    Enum.filter(localized_sections(), fn
      {:clients, _} ->
        Ritmica.Permissions.available?(org, :customers)

      {:waitlist, _} ->
        window_post_available?(org)

      {:notifications, _} ->
        Ritmica.Permissions.available?(org, :notifications) and
          (org.role == :owner or (org.role == :admin and org.manage_notifications))

      {:audit, _} ->
        org.role == :owner
    end)
  end

  def path(org, section, branch, params \\ %{}) do
    query = if branch, do: Map.put(params, "branch", branch), else: params
    base = "/admin/organizations/#{org}/operations/#{section}"
    if map_size(query) == 0, do: base, else: base <> "?" <> URI.encode_query(query)
  end

  def from_journal(org, section, branch, day, today, params) do
    journal = params |> Map.take(JournalPaths.filter_keys()) |> URI.encode_query()

    query =
      case section do
        :waitlist ->
          %{}

        :windows ->
          search_day = if Date.before?(day, today), do: today, else: day

          params |> Map.take(~w(performer service)) |> Map.put("day", search_day)
      end

    path(org, section, branch.id, Map.put(query, "journal", journal))
  end

  def keep_journal(params, %{"journal" => journal}) when is_binary(journal),
    do: Map.put(params, "journal", journal)

  def keep_journal(params, _), do: params

  @impl true
  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(
       data: nil,
       notice: nil,
       editor_id: Ecto.UUID.generate(),
       next_notice: nil,
       errors: %{},
       draft: %{},
       form_key: Ecto.UUID.generate(),
       registry_history: %{},
       exchange_key: Ecto.UUID.generate()
     )}
  end

  @impl true
  def handle_params(params, _, socket) do
    {:noreply,
     socket
     |> assign(
       params: params,
       client_filters: client_filters(params),
       notice: socket.assigns.next_notice,
       editor_id: Ecto.UUID.generate(),
       next_notice: nil,
       errors: %{},
       draft: %{},
       form_key: Ecto.UUID.generate()
     )
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket) do
    {:noreply,
     socket
     |> assign(
       draft: %{},
       errors: %{},
       exchange_key: Ecto.UUID.generate(),
       editor_id: Ecto.UUID.generate()
     )
     |> refresh()}
  end

  def handle_info({:customer_saved, editor, customer}, socket) do
    case socket.assigns do
      %{editor_id: ^editor, data: %{section: :clients, org: org, branch: branch}} ->
        params = Map.put(socket.assigns.client_filters, "client", customer)

        {:noreply,
         socket
         |> assign(next_notice: gettext("Клиент сохранён."))
         |> push_patch(to: path(org.id, :clients, branch.id, params))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_info({:waitlist_delivery_changed, org, branch}, socket) do
    case socket.assigns.data do
      %{section: :waitlist, org: %{id: ^org}, branch: %{id: ^branch}} ->
        {:noreply, refresh(socket)}

      _ ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_event(event, params, socket) do
    cond do
      not authenticated?(socket) -> {:noreply, redirect(socket, to: "/admin/sign-in")}
      event == "retry" -> {:noreply, refresh(socket)}
      is_nil(socket.assigns.data) -> {:noreply, refresh(socket)}
      socket.assigns.data[:exchange_kind] -> {:noreply, socket}
      true -> {:noreply, command(event, params, socket)}
    end
  end

  defp authenticated?(socket) do
    %{actor: actor, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, "staff"))
  end

  defp refresh(socket) do
    if authenticated?(socket) do
      case load(socket.assigns) do
        {:ok, data} ->
          socket =
            if exchange_scope(socket.assigns.data) == exchange_scope(data),
              do: socket,
              else: assign(socket, exchange_key: Ecto.UUID.generate())

          socket |> assign(data: data) |> remember_registry(data)

        {:error, reason} ->
          assign(socket, data: nil, notice: message(reason))
      end
    else
      redirect(assign(socket, data: nil), to: "/admin/sign-in")
    end
  rescue
    DBConnection.ConnectionError -> assign(socket, data: nil, notice: message(:offline))
  end

  defp remember_registry(socket, %{section: section, org: org, branch: branch})
       when section in [:audit, :notifications] do
    history =
      Map.put(
        socket.assigns.registry_history,
        {org.id, branch.id, section},
        RegistryFilters.params(section, socket.assigns.params)
      )

    assign(socket, registry_history: history)
  end

  defp remember_registry(socket, _), do: socket

  defp registry_paths(nil, _), do: %{}

  defp registry_paths(%{org: org, branch: branch}, history) do
    Map.new([:audit, :notifications], fn section ->
      params = Map.get(history, {org.id, branch.id, section}, %{})
      {section, path(org.id, section, branch.id, params)}
    end)
  end

  defp exchange_scope(%{exchange_kind: kind, org: org, branch: branch}),
    do: {org.id, branch.id, kind}

  defp exchange_scope(_), do: nil

  defp load(%{actor: actor, params: params} = assigns) do
    org_id = id(params["org"])

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id)),
         {section, title} <-
           Enum.find(available_sections(org), &(to_string(elem(&1, 0)) == params["section"])),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         {:ok, branch} <- select_branch(branches, params["branch"]),
         data = %{org: org, section: section, title: title, branches: branches, branch: branch},
         data = put_journal_return(data, params),
         {:ok, details} <- load_section(data, assigns) do
      {:ok, Map.merge(data, details)}
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  defp put_journal_return(%{section: section} = data, %{"journal" => journal})
       when section in [:waitlist, :windows] and is_binary(journal) do
    params = URI.decode_query(journal)
    Map.merge(data, %{journal_return: journal_return(data, params), journal_day: params["day"]})
  end

  defp put_journal_return(data, _), do: data

  def window_post_available?(org),
    do: manager?(org) and Ritmica.Permissions.available?(org, :waitlist)

  defp available_sections(org) do
    posts =
      if window_post_available?(org), do: [windows: gettext("Картинка свободных окон")], else: []

    sections(org) ++
      posts ++
      if manager?(org) and Ritmica.Permissions.available?(org, :exchange),
        do: [{:visit_exchange, gettext("Обмен визитов с Excel")}],
        else: []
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

  defp load_section(%{section: :clients} = data, %{params: %{"client" => _} = params} = assigns),
    do: CustomerCard.load(data, assigns.actor, params)

  defp load_section(%{section: :clients} = data, assigns) do
    %{org: org, branch: branch} = data

    with {:ok, page} <-
           customers(
             data,
             assigns.actor,
             assigns.client_filters["q"] || "",
             id(assigns.client_filters["cursor"]),
             assigns.client_filters["sort"]
           ),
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
         {:ok, page} <- customers(data, actor, assigns.client_filters["q"] || "", nil) do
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

  defp load_section(%{section: :notifications} = data, assigns),
    do:
      DeliveryRegistry.load(
        assigns.actor,
        data,
        RegistryFilters.params(:notifications, assigns.params)
      )

  defp load_section(%{section: :audit} = data, assigns),
    do: AuditRegistry.load(assigns.actor, data, RegistryFilters.params(:audit, assigns.params))

  defp customers(%{org: org, branch: branch}, actor, term, cursor, sort \\ nil) do
    criterion = if contacts?(org) and phone_query?(term), do: :phone, else: :name

    case Customers.search(
           actor,
           org.id,
           branch.id,
           {criterion, term},
           30,
           cursor || 0,
           RitmicaWeb.FilterBar.customer_order(sort)
         ) do
      {:error, :invalid_phone} -> {:ok, %{rows: [], next: nil}}
      result -> result
    end
  end

  defp client_filters(params) do
    context =
      params
      |> Map.take(
        ~w(network_return network_source customer_history_return) ++ CustomerCard.crm_keys()
      )
      |> Map.filter(fn {_, value} -> is_binary(value) end)

    query = text_filter(params["q"], 640)
    cursor = id(params["cursor"])

    context
    |> put_filter("q", if(query != "", do: query))
    |> put_filter("cursor", cursor)
    |> put_filter("sort", if(params["sort"] in ["name", "newest"], do: params["sort"]))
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
      {:ok, %{exchange_kind: kind, journal_return: journal_return(data, assigns.params)}}
    else
      {:error, :forbidden}
    end
  end

  defp command(
         "search",
         %{"query" => term} = values,
         %{assigns: %{data: %{section: section}}} = socket
       )
       when section in [:clients, :waitlist] and is_binary(term) and byte_size(term) <= 640 do
    if String.valid?(term) and not String.contains?(term, <<0>>) do
      case socket.assigns.data do
        %{section: :clients, org: org, branch: branch} ->
          push_patch(socket,
            to:
              path(
                org.id,
                :clients,
                branch.id,
                client_filters(%{"q" => term, "sort" => values["sort"]})
              ),
            replace: true
          )

        %{section: :waitlist, org: org, branch: branch} ->
          params =
            Map.merge(
              Map.take(socket.assigns.params, ["entry", "day"]),
              client_filters(%{"q" => term})
            )
            |> keep_journal(socket.assigns.params)

          push_patch(socket, to: path(org.id, :waitlist, branch.id, params), replace: true)
      end
    else
      failure(socket, {:error, :invalid_selection})
    end
  end

  defp command(
         "filter",
         filters,
         %{assigns: %{data: %{section: section, org: org, branch: branch}}} = socket
       )
       when section in [:notifications, :audit] do
    push_patch(socket,
      to: path(org.id, section, branch.id, RegistryFilters.submitted(section, filters))
    )
  end

  defp command(
         "save-note",
         %{"body" => body, "key" => key},
         %{assigns: %{actor: actor, data: %{client: client, org: org}}} = socket
       ) do
    result = Notes.create_customer_note(actor, org.id, client.id, body, key)
    complete(socket, result, gettext("Заметка сохранена."), %{"body" => body}, "customer-note")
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

    complete(
      socket,
      result,
      gettext("Категория и этап сохранены."),
      params,
      "customer-classification"
    )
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

    complete(socket, result, gettext("Согласие записано."), params, "customer-consent")
  end

  defp command(
         "add-entry",
         params,
         %{assigns: %{actor: actor, data: %{section: :waitlist, org: org, branch: branch}}} =
           socket
       ) do
    attrs = Map.take(params, ~w(customer_id service_id performer_id from_date to_date))
    result = Waitlist.add(actor, org.id, Map.put(attrs, "branch_id", branch.id), params["key"])
    complete(socket, result, gettext("Запрос добавлен."), attrs, "wait-entry-form")
  end

  defp command(
         "close-entry",
         _,
         %{assigns: %{actor: actor, data: %{entry: %{id: entry}, org: org, branch: branch}}} =
           socket
       ) do
    case Waitlist.close(actor, org.id, entry) do
      {:ok, _} ->
        params =
          socket.assigns.client_filters |> Map.take(["q"]) |> keep_journal(socket.assigns.params)

        socket
        |> assign(next_notice: gettext("Запрос закрыт."))
        |> push_patch(to: path(org.id, :waitlist, branch.id, params))

      error ->
        failure(socket, error)
    end
  end

  defp command(
         "save-rules",
         %{"event" => event} = params,
         %{assigns: %{actor: actor, data: %{section: :notifications, events: events, org: org}}} =
           socket
       ) do
    case DeliveryRegistry.save(actor, org.id, events, event, params) do
      {:ok, _} -> socket |> assign(notice: gettext("Правило сохранено."), draft: %{}) |> refresh()
      error -> failure(socket, error, params)
    end
  end

  defp command(_, _, socket), do: socket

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

  defp text_filter(raw, max)
       when is_binary(raw) and byte_size(raw) >= 1 and byte_size(raw) <= max do
    if String.valid?(raw) and not String.contains?(raw, <<0>>), do: String.trim(raw)
  end

  defp text_filter(_, _), do: nil
  defp put_filter(map, _, nil), do: map
  defp put_filter(map, key, value), do: Map.put(map, key, value)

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

  defp journal_return(data, params) do
    JournalPaths.journal_path(
      data.org.id,
      data.branch.id,
      Map.take(params, JournalPaths.filter_keys())
    )
  end

  defp customer_options(rows) do
    Enum.map(rows, fn client ->
      label = if client.phone, do: client.name <> " " <> client.phone, else: client.name
      {label, client.id}
    end)
  end

  defp person_name(people, id) do
    case Enum.find(people, &(&1.id == id)) do
      %{name: name} -> name
      _ -> "—"
    end
  end

  defp message(:forbidden), do: gettext("Операция недоступна для вашей роли.")
  defp message(:not_found), do: gettext("Объект недоступен.")
  defp message(:branch_missing), do: gettext("Выберите доступный филиал.")
  defp message(:offline), do: gettext("Не удалось загрузить данные. Повторите попытку.")

  defp message(:invalid_selection), do: gettext("Проверьте выбранные значения и диапазон дат.")
  defp message(:invalid_hours), do: gettext("Укажите целое число часов от 0 до 720.")
  defp message(%Ecto.Changeset{}), do: gettext("Проверьте выделенные поля.")
  defp message(_), do: gettext("Операцию не удалось выполнить. Повторите попытку.")
end

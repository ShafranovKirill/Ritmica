defmodule RitmicaWeb.OperationsLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, initials: 1]

  alias Ritmica.{
    Catalog,
    Customers,
    DataExchange
  }

  alias Ritmica.{Organizations, Waitlist}
  alias RitmicaWeb.{AdminFields, JournalPaths}

  alias RitmicaWeb.OperationsLive.{
    AuditRegistry,
    Availability,
    CustomerCard,
    CustomerEditor,
    DeliveryRegistry,
    Exchange,
    RegistryFilters
  }

  defp localized_sections(),
    do: [
      {:clients, gettext("Клиенты")},
      {:notifications, gettext("Уведомления")},
      {:audit, gettext("История операций")}
    ]

  def sections(nil), do: []

  def sections(org) do
    Enum.filter(localized_sections(), fn
      {:clients, _} ->
        Ritmica.Permissions.available?(org, :customers)

      {:notifications, _} ->
        Ritmica.Permissions.available?(org, :notifications) and
          (org.role == :owner or (org.role == :admin and org.manage_notifications))

      {:audit, _} ->
        org.role == :owner
    end)
  end

  def path(org, section, branch, params \\ %{}) do
    query = if branch, do: Map.put(params, "branch", branch), else: params
    suffix = if section == :audit, do: "settings/service", else: "operations/#{section}"
    base = "/panel/companies/#{org}/#{suffix}"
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
       registry_history: %{},
       exchange_key: Ecto.UUID.generate()
     )}
  end

  @impl true
  def handle_params(params, uri, socket) do
    {params, trail} = RitmicaWeb.PageTrail.read(params, uri, socket.assigns.actor)
    socket = assign(socket, :trail, trail)

    params =
      if socket.assigns.live_action == :settings_service,
        do: Map.put(params, "section", "audit"),
        else: params

    {:noreply,
     socket
     |> assign(
       params: params,
       client_filters: client_filters(params),
       notice: socket.assigns.next_notice,
       editor_id: Ecto.UUID.generate(),
       next_notice: nil,
       errors: %{},
       draft: %{}
     )
     |> refresh(:patch)}
  end

  @impl true
  def handle_info({:empty_registry, current, to}, socket),
    do: RitmicaWeb.Pagination.recover(socket, current, to)

  def handle_info(:workplace_access_changed, socket) do
    {:noreply,
     socket
     |> RitmicaWeb.PageTrail.reset()
     |> assign(registry_history: %{}, data: nil)
     |> update(:client_filters, &Map.delete(&1, "cursor"))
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
         |> assign(next_notice: gettext("Клиент сохранён."), data: nil)
         |> push_patch(to: path(org.id, :clients, branch.id, params))}

      _ ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_event(event, params, socket) do
    cond do
      event == "retry" -> {:noreply, refresh(socket)}
      is_nil(socket.assigns.data) -> {:noreply, refresh(socket)}
      socket.assigns.data[:exchange_kind] -> {:noreply, socket}
      true -> {:noreply, command(event, params, socket)}
    end
  end

  defp refresh(socket, mode \\ :reload) do
    case load(Map.put(socket.assigns, :load_mode, mode)) do
      {:ok, data} ->
        socket =
          if exchange_scope(socket.assigns.data) == exchange_scope(data),
            do: socket,
            else: assign(socket, exchange_key: Ecto.UUID.generate())

        socket
        |> assign(data: Map.put(data, :trail, socket.assigns.trail))
        |> remember_registry(data)

      {:error, reason} ->
        %{actor: actor, params: params} = socket.assigns

        if params["client"] && params["via"] && id(params["org"]) do
          org = %{id: id(params["org"])}

          fallback =
            path(
              org.id,
              :clients,
              id(params["branch"]),
              Map.take(params, ~w(q sort cursor page_ref))
            )

          target =
            case RitmicaWeb.EntityTrail.pop(actor, org, params) do
              {_, url} -> url
              _ -> fallback
            end

          push_navigate(socket, to: target, replace: true)
        else
          assign(socket, data: nil, notice: message(reason))
        end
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
    notifications = Map.get(history, {org.id, branch.id, :notifications}, %{})
    %{notifications: path(org.id, :notifications, branch.id, notifications)}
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

  def window_post_available?(org), do: waitlist_available?(org)

  def waitlist_available?(org),
    do: manager?(org) and Ritmica.Permissions.available?(org, :waitlist)

  defp available_sections(org) do
    journal_sections =
      if waitlist_available?(org),
        do: [waitlist: gettext("Лист ожидания"), windows: gettext("Картинка свободных окон")],
        else: []

    sections(org) ++
      journal_sections ++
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
    do: load_customer(data, assigns, params)

  defp load_section(%{section: :clients} = data, assigns) do
    customer_list(data, assigns)
  end

  defp load_section(%{section: :waitlist}, _assigns), do: {:ok, %{}}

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

  defp load_customer(data, assigns, params) do
    with {:ok, card} <- CustomerCard.load(data, assigns.actor, params),
         {:ok, list} <- card_background(data, assigns, card) do
      {:ok, Map.merge(list, card)}
    end
  end

  defp card_background(data, assigns, %{back: nil, standalone: false, client: client}),
    do: card_list(data, assigns, client)

  defp card_background(data, %{params: %{"tab" => "edit"}} = assigns, _) do
    with {:ok, people} <-
           Ritmica.Scheduling.journal_performers(assigns.actor, data.org.id, data.branch.id),
         do: {:ok, %{people: people}}
  end

  defp card_background(_, _, _), do: {:ok, %{}}

  # Only a patch within the same open card may reuse its background list.
  # Reopening, PubSub and successful commands always use a fresh page.
  defp card_list(data, assigns, client) do
    key = list_key(data, assigns)

    case assigns do
      %{load_mode: :patch, data: %{client: ^client, list_key: ^key} = previous} ->
        {:ok, Map.take(previous, [:list_key, :page, :people, :exchange?])}

      _ ->
        customer_list(data, assigns)
    end
  end

  defp list_key(data, assigns) do
    {assigns.actor, data.org, data.branch.id, data.branches,
     Map.take(assigns.client_filters, ~w(q cursor sort))}
  end

  defp customer_list(data, assigns) do
    %{org: org, branch: branch} = data

    with {:ok, page} <-
           customers(
             data,
             assigns.actor,
             assigns.client_filters["q"] || "",
             assigns.client_filters["cursor"],
             assigns.client_filters["sort"]
           ),
         {:ok, people} <- Ritmica.Scheduling.journal_performers(assigns.actor, org.id, branch.id) do
      {:ok,
       %{
         list_key: list_key(data, assigns),
         page: page,
         people: people,
         exchange?: DataExchange.permitted?(assigns.actor, org.id, branch.id, :customers)
       }}
    end
  end

  def waitlist_data(actor, data, params) do
    %{org: org, branch: branch} = data

    with {:ok, page} <-
           Waitlist.overview_page(
             actor,
             org.id,
             branch.id,
             params["sort"],
             params["page"],
             id(params["entry"])
           ),
         {:ok, deliveries} <-
           Waitlist.sms_deliveries(actor, org.id, branch.id, %{
             entry_ids: Enum.map(page.rows, & &1.id),
             limit: Ritmica.ListPage.size()
           }),
         {:ok, catalog} <- catalog(data, actor) do
      selected = page.selected
      recipient = if selected, do: Waitlist.sms_recipient(actor, org.id, selected.id)

      {:ok,
       Map.merge(catalog, %{
         entries: page.rows,
         wait_page: page,
         entry: selected,
         recipient: recipient,
         deliveries: Map.new(Enum.reverse(deliveries), &{&1.entry_id, &1})
       })}
    end
  end

  defp customers(%{org: org, branch: branch}, actor, term, cursor, sort) do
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
        ~w(standalone network_return network_source customer_history_return from_schedule via page_ref) ++
          CustomerCard.crm_keys()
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
         {:ok, people} <- Ritmica.Scheduling.journal_performers(actor, org.id, branch.id) do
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
         %{assigns: %{data: %{section: :clients, org: org, branch: branch}}} = socket
       )
       when is_binary(term) and byte_size(term) <= 640 do
    if String.valid?(term) and not String.contains?(term, <<0>>) do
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
    else
      failure(socket, {:error, :invalid_selection})
    end
  end

  defp command(
         "audit-size",
         %{"size" => size},
         %{assigns: %{data: %{section: :audit, org: org, branch: branch}}} = socket
       ) do
    params =
      RegistryFilters.params(:audit, socket.assigns.params)
      |> Map.drop(~w(before record))
      |> Map.put("size", AuditRegistry.page_size(size))

    push_patch(socket, to: path(org.id, :audit, branch.id, params))
  end

  defp command(
         "audit-type",
         %{"_target" => ["subject_type"]} = filters,
         %{assigns: %{data: %{section: :audit}}} = socket
       ) do
    command("filter", Map.delete(filters, "subject"), socket)
  end

  defp command("audit-type", %{"_target" => ["sort"]} = filters, socket),
    do: command("filter", filters, socket)

  defp command("audit-type", _, socket), do: socket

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
         event,
         params,
         %{assigns: %{actor: actor, data: %{client: client, org: org}}} = socket
       )
       when event in ["classify-customer", "save-consent"] do
    {form, notice} = CustomerCard.saved(event)

    complete(
      socket,
      CustomerCard.save(event, params, actor, org.id, client.id),
      notice,
      params,
      form
    )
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
    |> assign(notice: notice, draft: %{}, errors: %{})
    |> push_event("editor:saved", %{id: form, reset: true})
    |> refresh()
  end

  defp complete(socket, error, _notice, draft, form),
    do: socket |> failure(error, draft) |> push_event("editor:invalid", %{id: form})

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

  defp person_name(people, id) do
    case Enum.find(people, &(&1.id == id)) do
      %{name: name} -> name
      _ -> "—"
    end
  end

  def message(:forbidden), do: gettext("Операция недоступна для вашей роли.")
  def message(:not_found), do: gettext("Объект недоступен.")
  def message(:branch_missing), do: gettext("Выберите доступную локацию.")
  def message(:offline), do: gettext("Не удалось загрузить данные. Повторите попытку.")

  def message(:invalid_selection), do: gettext("Проверьте выбранные значения и диапазон дат.")
  def message(:invalid_hours), do: gettext("Укажите целое число часов от 0 до 720.")
  def message(%Ecto.Changeset{}), do: gettext("Проверьте выделенные поля.")
  def message(_), do: gettext("Операцию не удалось выполнить. Повторите попытку.")
end

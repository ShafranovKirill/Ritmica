defmodule RitmicaWeb.NetworkRecordsLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.JournalComponents, only: [local: 3, status_label: 1]

  alias RitmicaWeb.OperationsLive.CustomerCard
  alias Ritmica.{NetworkRecords, Organizations}

  alias RitmicaWeb.{
    AdminFields,
    JournalPaths,
    NetworkWorkspace,
    PeriodFilters,
    WorkplaceScope
  }

  @impl true
  def mount(_, _, socket), do: {:ok, socket}

  @impl true
  def handle_params(params, uri, socket) do
    {params, trail} = RitmicaWeb.PageTrail.read(params, uri, socket.assigns.actor)

    {:noreply,
     socket
     |> assign(
       params: params,
       trail: trail,
       editor_id: Ecto.UUID.generate(),
       card_feedback: nil,
       card_errors: %{},
       draft: %{}
     )
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  def handle_info({:empty_registry, current, to}, socket),
    do: RitmicaWeb.Pagination.recover(socket, current, to)

  def handle_info({:customer_saved, editor, id}, socket) do
    case socket.assigns do
      %{editor_id: ^editor, customer: %{client: %{id: ^id, branch_id: branch}}} = assigns ->
        {:noreply,
         push_patch(socket,
           to: card_path(assigns, %{"client" => id, "client_branch" => branch}),
           replace: true
         )}

      _ ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_event(event, params, %{assigns: %{customer: %{client: _}}} = socket)
      when event in ["classify-customer", "save-consent"],
      do: CustomerCard.submit(socket, event, params, &refresh/1)

  def handle_event("search", %{"customer_name" => name}, %{assigns: %{kind: :customers}} = socket) do
    filters = socket.assigns.filters |> Map.delete("page") |> Map.put("customer_name", name)
    handle_event("filter", filters, socket)
  end

  def handle_event("filter", filters, socket) do
    case workspace(socket) do
      {:ok, org, _branches, _branch, source} ->
        kind = socket.assigns.kind
        query = NetworkWorkspace.record_filters(kind, filters)

        submitted =
          filters
          |> Map.take(NetworkRecords.filter_keys(kind))
          |> Map.reject(fn {_, value} -> value == "" end)

        if submitted == query do
          query =
            if visit_rows?(kind),
              do: PeriodFilters.preserve_clear(query, filters, "starts_on", "ends_on"),
              else: query

          query = NetworkWorkspace.record_params(kind, socket.assigns.params, query)
          {:noreply, push_patch(socket, to: NetworkWorkspace.path(org.id, kind, source, query))}
        else
          {:noreply, assign(socket, result: nil, error: :invalid_filters)}
        end

      _ ->
        {:noreply, refresh(socket)}
    end
  end

  defp workspace(%{assigns: %{actor: actor, params: params}} = socket) do
    with {:ok, id} <- WorkplaceScope.id_param(params["org"]),
         {:ok, organizations} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(organizations, &(&1.id == id)),
         {:ok, branches} <- Organizations.list_branches(actor, id),
         {:ok, all} <-
           Organizations.list_branches(
             actor,
             id,
             NetworkRecords.permission(socket.assigns.live_action)
           ) do
      branch = NetworkWorkspace.source(branches, params["branch"])

      {:ok, Map.put(org, :working_branches, branches), all, branch,
       NetworkWorkspace.return_context(branch, params)}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp refresh(%{assigns: %{actor: actor, params: params, live_action: kind}} = socket) do
    with {:ok, org, branches, branch, source} <- workspace(socket),
         {:ok, services} <-
           if(visit_rows?(kind),
             do: NetworkRecords.service_names(actor, org.id, kind),
             else: {:ok, []}
           ),
         effective = effective_filters(kind, params, branch || List.first(branches)),
         {result, error} when error != :forbidden <- read(actor, org.id, kind, effective) do
      assign(socket,
        org: org,
        kind: kind,
        branch: branch,
        branches: branches,
        source: source,
        services: services,
        filters: NetworkWorkspace.record_filters(kind, effective),
        statuses:
          if(kind == :customers && result,
            do:
              RitmicaWeb.OperationsLive.CustomerCard.statuses(
                actor,
                org,
                Enum.map(result.rows, & &1.id)
              ),
            else: %{}
          ),
        result: result,
        error: error
      )
      |> load_card()
    else
      _ -> unavailable(socket)
    end
  rescue
    DBConnection.ConnectionError -> socket |> unavailable() |> assign(error: :offline)
  end

  defp load_card(
         %{assigns: %{kind: :customers, result: %{}, params: %{"client" => _}} = a} = socket
       ) do
    card = Map.take(a.params, ~w(client client_branch tab before entries_page))

    case CustomerCard.load_overlay(
           a.actor,
           %{org: a.org, branches: a.org.working_branches},
           card,
           a.trail
         ) do
      {:ok, customer} -> assign(socket, customer: customer)
      {:error, _} -> assign(socket, customer: nil, error: :client_unavailable)
    end
  end

  defp load_card(socket), do: assign(socket, customer: nil)

  defp open_path(assigns, row) do
    if RitmicaWeb.TableLinks.working?(assigns.org, row.customer_branch_id) &&
         Ritmica.Permissions.available?(assigns.org, :customers) do
      card_path(assigns, %{"client" => row.customer_id, "client_branch" => row.customer_branch_id})
    end
  end

  defp card_path(assigns, card) do
    source = Map.take(assigns.params, ["page" | NetworkRecords.filter_keys(:customers)])
    NetworkWorkspace.path(assigns.org.id, :customers, assigns.source, Map.merge(source, card))
  end

  defp effective_filters(kind, params, branch) when kind in [:records, :customer_history],
    do:
      PeriodFilters.default(
        params,
        (branch && branch.time_zone) || "Etc/UTC",
        "starts_on",
        "ends_on"
      )

  defp effective_filters(_, params, _), do: params

  defp read(actor, org, kind, params) do
    case NetworkRecords.list(actor, org, kind, params) do
      {:ok, result} -> {result, nil}
      {:error, reason} -> {nil, reason}
    end
  end

  defp unavailable(socket) do
    assign(socket,
      customer: nil,
      org: nil,
      kind: socket.assigns.live_action,
      branch: nil,
      branches: [],
      source: nil,
      result: nil,
      error: :forbidden
    )
  end

  defp title(:records), do: gettext("Реестр записей")
  defp title(:customers), do: gettext("Клиенты компании")
  defp title(:customer_history), do: gettext("История клиента")

  defp section(:records), do: :network_records
  defp section(:customers), do: :network_customers
  defp section(:customer_history), do: :network_customers

  defp visit_rows?(kind), do: kind in [:records, :customer_history]

  defp sort_options(:customers),
    do: [
      {gettext("Сначала новые"), ""},
      {gettext("По имени клиента"), "customer"},
      {gettext("По локации"), "branch"}
    ]

  defp sort_options(_),
    do: [
      {gettext("Сначала новые"), ""},
      {gettext("Сначала ранние"), "oldest"},
      {gettext("По услуге"), "service"},
      {gettext("По локации"), "branch"},
      {gettext("По имени клиента"), "customer"},
      {gettext("Сначала подтверждённые"), "status"}
    ]

  defp error_message(:invalid_phone), do: gettext("Проверьте номер телефона.")

  defp error_message(:client_unavailable), do: gettext("Карточка клиента недоступна.")

  defp error_message(:invalid_filters),
    do: gettext("Проверьте фильтры и период. Укажите обе даты и выберите период до 366 дней.")

  defp error_message(:offline), do: gettext("Данные временно недоступны.")
  defp error_message(_), do: gettext("Раздел или локация недоступны.")

  defp result_path(assigns, page) do
    filters = Map.put(assigns.filters, "page", page)
    query = NetworkWorkspace.record_params(assigns.kind, assigns.params, filters)
    NetworkWorkspace.path(assigns.org.id, assigns.kind, assigns.source, query)
  end

  defp reset_path(assigns) do
    query = NetworkWorkspace.record_params(assigns.kind, assigns.params, %{})
    NetworkWorkspace.path(assigns.org.id, assigns.kind, assigns.source, query)
  end

  defp customers_path(assigns) do
    NetworkWorkspace.record_return(assigns.org, :customers, assigns.params) ||
      NetworkWorkspace.path(assigns.org.id, :customers, assigns.source)
  end

  defp history_path(assigns, row) do
    NetworkWorkspace.path(assigns.org.id, :customer_history, assigns.source, %{
      "customer" => row.id,
      "all_dates" => "1",
      "network_return" => record_origin(assigns)
    })
  end

  defp record_origin(assigns) do
    NetworkWorkspace.record_origin(
      assigns.kind,
      assigns.source,
      Map.merge(assigns.params, assigns.filters),
      assigns.result.page
    )
  end

  defp export_path(assigns) do
    query = assigns.filters
    path = "/panel/companies/#{assigns.org.id}/network/#{assigns.kind}/export"
    if query == %{}, do: path, else: path <> "?" <> Plug.Conn.Query.encode(query)
  end

  defp customer_origin(%{kind: :customer_history} = assigns),
    do: %{"customer_history_return" => record_origin(assigns)}

  defp customer_origin(assigns),
    do: %{"network_source" => to_string(assigns.kind), "network_return" => record_origin(assigns)}

  defp record_path(assigns, row) do
    day = local(row.starts_at, row.time_zone, "%Y-%m-%d")
    key = if assigns.kind == :records, do: "network_return", else: "customer_history_return"

    JournalPaths.visit_path(assigns.org.id, row.id, %{key => record_origin(assigns), "day" => day})
  end
end

defmodule RitmicaWeb.NetworkRecordsLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.JournalComponents, only: [local: 3, status_label: 1]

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
  def handle_params(params, _, socket),
    do: {:noreply, socket |> assign(params: params) |> refresh()}

  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  @impl true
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
    if WorkplaceScope.authenticated?(socket) do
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
    else
      {:error, :unauthenticated}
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
        result: result,
        error: error
      )
    else
      {:error, :unauthenticated} -> socket |> unavailable() |> redirect(to: "/admin/sign-in")
      _ -> unavailable(socket)
    end
  rescue
    DBConnection.ConnectionError -> socket |> unavailable() |> assign(error: :offline)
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
  defp title(:customers), do: gettext("Клиенты")
  defp title(:customer_history), do: gettext("История клиента")

  defp section(:records), do: :network_records
  defp section(:customers), do: :network_customers
  defp section(:customer_history), do: :network_customers

  defp visit_rows?(kind), do: kind in [:records, :customer_history]

  defp page_numbers(_, total) when total <= 7, do: Enum.to_list(1..total)

  defp page_numbers(current, total) do
    [1, current - 1, current, current + 1, total]
    |> Enum.filter(&(&1 in 1..total))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.chunk_every(2, 1)
    |> Enum.flat_map(fn
      [n, next] when next > n + 1 -> [n, :gap]
      [n | _] -> [n]
    end)
  end

  defp active_options(filters) do
    count = map_size(Map.take(filters, ~w(service sort status size customer_name customer_phone)))
    if count > 0, do: count
  end

  defp sort_options(:customers),
    do: [
      {gettext("Сначала новые"), ""},
      {gettext("По имени клиента"), "customer"},
      {gettext("По филиалу"), "branch"}
    ]

  defp sort_options(_),
    do: [
      {gettext("Сначала новые"), ""},
      {gettext("Сначала ранние"), "oldest"},
      {gettext("По услуге"), "service"},
      {gettext("По филиалу"), "branch"},
      {gettext("По имени клиента"), "customer"},
      {gettext("Сначала подтверждённые"), "status"}
    ]

  defp error_message(:invalid_phone), do: gettext("Проверьте номер телефона.")

  defp error_message(:invalid_filters),
    do: gettext("Проверьте фильтры и период. Укажите обе даты и выберите период до 366 дней.")

  defp error_message(:offline), do: gettext("Данные временно недоступны.")
  defp error_message(_), do: gettext("Раздел или филиал недоступен.")

  defp result_path(assigns, page) do
    filters = Map.put(assigns.filters, "page", page)
    query = NetworkWorkspace.record_params(assigns.kind, assigns.params, filters)
    NetworkWorkspace.path(assigns.org.id, assigns.kind, assigns.source, query)
  end

  defp column_filter(assigns) do
    ~H"""
    <form phx-submit="filter" phx-change="filter">
      <input :for={{k, v} <- @filters} :if={k != @field} type="hidden" name={k} value={v} />
      <AdminFields.field type="search" name={@field} label={@label} value={@filters[@field]} phx-debounce="400" />
    </form>
    """
  end

  defp remove_filter(assigns, key) do
    query =
      NetworkWorkspace.record_params(
        assigns.kind,
        assigns.params,
        Map.delete(assigns.filters, key)
      )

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
    path = "/admin/organizations/#{assigns.org.id}/network/#{assigns.kind}/export"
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

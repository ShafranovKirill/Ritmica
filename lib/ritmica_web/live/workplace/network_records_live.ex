defmodule RitmicaWeb.NetworkRecordsLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.JournalComponents, only: [local: 3, status_label: 1]

  alias Ritmica.{NetworkRecords, Organizations}
  alias RitmicaWeb.{AdminFields, JournalPaths, NetworkWorkspace, OperationsLive, WorkplaceScope}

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
           %{role: :owner} = org <- Enum.find(organizations, &(&1.id == id)),
           {:ok, branches} <- Organizations.list_branches(actor, id) do
        branch = NetworkWorkspace.source(branches, params["branch"])
        {:ok, org, branches, branch, NetworkWorkspace.return_context(branch, params)}
      else
        _ -> {:error, :forbidden}
      end
    else
      {:error, :unauthenticated}
    end
  end

  defp refresh(%{assigns: %{actor: actor, params: params, live_action: kind}} = socket) do
    with {:ok, org, branches, branch, source} <- workspace(socket),
         {result, error} when error != :forbidden <- read(actor, org.id, kind, params) do
      assign(socket,
        org: org,
        kind: kind,
        branch: branch,
        branches: branches,
        source: source,
        filters: NetworkWorkspace.record_filters(kind, params),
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

  defp title(:records), do: gettext("Записи")
  defp title(:customers), do: gettext("Клиенты")

  defp section(:records), do: :network_records
  defp section(:customers), do: :network_customers

  defp error_message(:invalid_phone), do: gettext("Проверьте номер телефона.")

  defp error_message(:invalid_filters),
    do: gettext("Проверьте фильтры и период. Укажите обе даты и выберите период до 366 дней.")

  defp error_message(:offline), do: gettext("Данные временно недоступны.")
  defp error_message(_), do: gettext("Раздел или филиал недоступен.")

  defp result_path(assigns, page) do
    query = NetworkWorkspace.record_filters(assigns.kind, assigns.params) |> Map.put("page", page)
    NetworkWorkspace.path(assigns.org.id, assigns.kind, assigns.source, query)
  end

  defp export_path(assigns) do
    query = NetworkWorkspace.record_filters(assigns.kind, assigns.params)
    path = "/admin/organizations/#{assigns.org.id}/network/#{assigns.kind}/export"
    if query == %{}, do: path, else: path <> "?" <> Plug.Conn.Query.encode(query)
  end

  defp record_path(assigns, row) do
    from_network =
      %{
        "network_return" =>
          NetworkWorkspace.record_origin(
            assigns.kind,
            assigns.source,
            assigns.params,
            assigns.result.page
          )
      }

    case assigns.kind do
      :records ->
        day = local(row.starts_at, row.time_zone, "%Y-%m-%d")
        JournalPaths.visit_path(assigns.org.id, row.id, Map.put(from_network, "day", day))

      :customers ->
        OperationsLive.path(
          assigns.org.id,
          :clients,
          row.branch_id,
          Map.put(from_network, "client", row.id)
        )
    end
  end
end

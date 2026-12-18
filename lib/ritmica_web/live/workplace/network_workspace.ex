defmodule RitmicaWeb.NetworkWorkspace do
  @moduledoc false
  alias Ritmica.NetworkRecords
  alias RitmicaWeb.WorkplaceScope

  def reports?(%{enabled_blocks: blocks} = org),
    do: :reports_and_payroll in blocks and Ritmica.Permissions.available?(org, :network_reports)

  def reports?(_), do: false

  def loyalty?(%{enabled_blocks: blocks} = org),
    do: :passes_and_gift_cards in blocks and Ritmica.Permissions.available?(org, :shared_benefits)

  def loyalty?(_), do: false

  def landing(%{role: role} = org, branch) when role != :owner do
    cond do
      Ritmica.Permissions.available?(org, :network_catalog) -> path(org.id, :services, branch)
      reports?(org) -> path(org.id, :overview, branch)
      Ritmica.Permissions.available?(org, :network_customers) -> path(org.id, :customers, branch)
      Ritmica.Permissions.available?(org, :network_records) -> path(org.id, :records, branch)
      true -> RitmicaWeb.StudioLive.path(org.id, :settings_index, branch)
    end
  end

  def landing(%{mode: :master} = org, branch),
    do: path(org.id, if(reports?(org), do: :overview, else: :settings), branch)

  def landing(org, branch),
    do: path(org.id, if(reports?(org), do: :overview, else: :branches), branch)

  def path(org, section, branch, params \\ %{}) do
    segment =
      case section do
        :customer_history -> "customer-history"
        :network_analytics -> "analytics/network"
        :staff_analytics -> "analytics/staff"
        :branches -> "locations"
        "branches" -> "locations"
        _ -> section
      end

    base = "/panel/companies/#{org}/network/#{segment}"
    query = if branch, do: Map.put(params, "branch", branch), else: params
    if query == %{}, do: base, else: base <> "?" <> Plug.Conn.Query.encode(query)
  end

  def source(branches, nil), do: List.first(branches)

  def source(branches, raw) do
    with {:ok, id} <- WorkplaceScope.id_param(raw) do
      Enum.find(branches, &(&1.id == id))
    else
      _ -> nil
    end
  end

  def return_context(%{id: id}, _), do: id
  def return_context(nil, %{"branch" => _}), do: "unavailable"
  def return_context(nil, _), do: nil

  def record_filters(kind, params) do
    filters =
      params
      |> Map.take(NetworkRecords.filter_keys(kind))
      |> Map.filter(fn
        {key, value} when key in ["customer_name", "service"] ->
          is_binary(value) and byte_size(value) in 1..640

        {_, value} ->
          is_binary(value) and byte_size(value) in 1..40
      end)

    if kind in [:records, :customer_history] and params["all_dates"] == "1",
      do: Map.put(filters, "all_dates", "1"),
      else: filters
  end

  def record_origin(kind, source, params, page) do
    filters = record_params(kind, params, record_filters(kind, params)) |> Map.put("page", page)
    filters = if source, do: Map.put(filters, "branch", source), else: filters
    Plug.Conn.Query.encode(filters)
  end

  def record_params(:customer_history, params, filters) do
    with {:ok, id} <- WorkplaceScope.id_param(params["customer"]) do
      filters = Map.put(filters, "customer", id)

      case params["network_return"] do
        origin when is_binary(origin) and byte_size(origin) <= 2600 ->
          Map.put(filters, "network_return", origin)

        _ ->
          filters
      end
    else
      _ -> filters
    end
  end

  def record_params(_, _, filters), do: filters

  def record_return(org, kind, params) when kind in [:records, :customers, :customer_history] do
    if Ritmica.Permissions.available?(org, NetworkRecords.permission(kind)),
      do: return_path(org.id, kind, params)
  end

  def record_return(_, _, _), do: nil

  defp return_path(id, :customer_history, %{
         "customer_history_return" => origin
       })
       when is_binary(origin) and byte_size(origin) <= 8000 do
    params = Plug.Conn.Query.decode(origin)

    if match?({:ok, _}, WorkplaceScope.id_param(params["customer"])),
      do: record_return_path(id, :customer_history, params)
  rescue
    Plug.Conn.InvalidQueryError -> nil
  end

  defp return_path(id, kind, %{"network_return" => origin})
       when kind in [:records, :customers] and is_binary(origin) and byte_size(origin) <= 2600 do
    record_return_path(id, kind, Plug.Conn.Query.decode(origin))
  rescue
    Plug.Conn.InvalidQueryError -> nil
  end

  defp return_path(_, _, _), do: nil

  defp record_return_path(id, kind, params) do
    filters = record_params(kind, params, record_filters(kind, params))

    filters =
      case WorkplaceScope.id_param(params["page"]) do
        {:ok, page} -> Map.put(filters, "page", page)
        _ -> filters
      end

    source =
      case params["branch"] do
        "unavailable" ->
          "unavailable"

        raw ->
          case WorkplaceScope.id_param(raw) do
            {:ok, id} -> id
            _ -> nil
          end
      end

    path(id, kind, source, filters)
  end
end

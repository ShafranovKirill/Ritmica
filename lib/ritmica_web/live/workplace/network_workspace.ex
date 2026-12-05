defmodule RitmicaWeb.NetworkWorkspace do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  alias Ritmica.NetworkRecords
  alias RitmicaWeb.{JournalPaths, WorkplaceScope}

  def reports?(%{role: :owner, enabled_blocks: blocks}), do: :reports_and_payroll in blocks
  def reports?(_), do: false

  def loyalty?(%{role: :owner, enabled_blocks: blocks}), do: :passes_and_gift_cards in blocks
  def loyalty?(_), do: false

  def landing(org, branch),
    do: path(org.id, if(reports?(org), do: :overview, else: :branches), branch)

  def path(org, section, branch, params \\ %{}) do
    segment =
      case section do
        :customer_history -> "customer-history"
        :network_analytics -> "analytics/network"
        :staff_analytics -> "analytics/staff"
        _ -> section
      end

    base = "/admin/organizations/#{org}/network/#{segment}"
    query = if branch, do: Map.put(params, "branch", branch), else: params
    if query == %{}, do: base, else: base <> "?" <> Plug.Conn.Query.encode(query)
  end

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
    params
    |> Map.take(NetworkRecords.filter_keys(kind))
    |> Map.filter(fn
      {"customer_name", value} -> is_binary(value) and byte_size(value) in 1..640
      {_, value} -> is_binary(value) and byte_size(value) in 1..40
    end)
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

  def record_return(%{id: id, role: :owner}, :customer_history, %{
        "customer_history_return" => origin
      })
      when is_binary(origin) and byte_size(origin) <= 8000 do
    params = Plug.Conn.Query.decode(origin)

    if match?({:ok, _}, WorkplaceScope.id_param(params["customer"])),
      do: record_return_path(id, :customer_history, params)
  rescue
    Plug.Conn.InvalidQueryError -> nil
  end

  def record_return(%{id: id, role: :owner}, kind, %{"network_return" => origin})
      when kind in [:records, :customers] and is_binary(origin) and byte_size(origin) <= 2600 do
    record_return_path(id, kind, Plug.Conn.Query.decode(origin))
  rescue
    Plug.Conn.InvalidQueryError -> nil
  end

  def record_return(_, _, _), do: nil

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

  attr(:org, :map, required: true)
  attr(:branch, :any, required: true)
  attr(:remember, :boolean, required: true)

  def return_link(assigns) do
    ~H"""
    <.link :if={@branch} navigate={JournalPaths.journal_path(@org.id, @branch.id, %{})} class="work-button work-outline">
      {gettext("В филиал · %{name}", name: @branch.name)}
    </.link>
    <.link :if={!@branch} navigate={"/admin/organizations/#{@org.id}"} class="work-button work-outline"
      data-workspace-return={if @remember, do: @org.id}
      data-picker-path={"/admin/organizations/#{@org.id}"}
      data-picker-label={gettext("Выбрать филиал")}
      data-return-label={gettext("В филиал · %{name}", name: "{branch}")}>
      {gettext("Выбрать филиал")}
    </.link>
    """
  end
end

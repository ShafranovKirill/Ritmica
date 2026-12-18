defmodule RitmicaWeb.OperatorLive.RegistryPaths do
  @moduledoc false
  def organization_tab(%{"tab" => tab})
      when tab in ~w(contacts access owners add_owner blocks domain branches new_branch profile site),
      do: tab

  def organization_tab(_), do: "profile"

  def id_param(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_input}
    end
  end

  def id_param(_), do: {:error, :invalid_input}

  def counterparty_tab(params) do
    if params["tab"] in ~w(business organizations), do: params["tab"], else: "data"
  end

  def counterparty_filters(params) do
    organization =
      case params["organization"] do
        "unassigned" ->
          "unassigned"

        raw ->
          case id_param(raw) do
            {:ok, id} -> to_string(id)
            _ -> ""
          end
      end

    %{"q" => search_term(params), "organization" => organization}
  end

  def counterparties_list_params(params) do
    filters =
      params
      |> counterparty_filters()
      |> Map.reject(fn {_, value} -> value == "" end)

    case Ritmica.ListPage.number(params["page"]) do
      1 -> filters
      page -> Map.put(filters, "page", page)
    end
  end

  def with_query(base, query) when map_size(query) == 0, do: base
  def with_query(base, query), do: base <> "?" <> URI.encode_query(query)

  def search_term(%{"q" => term}) when is_binary(term), do: String.slice(term, 0, 160)
  def search_term(_), do: ""

  def registry_link(base, params) do
    case search_term(%{"q" => params["return_q"]}) do
      "" -> base
      term -> with_query(base, %{"q" => term})
    end
  end

  def registry_context(params) do
    case search_term(params) do
      "" -> %{}
      term -> %{"return_q" => term}
    end
  end

  def branch_path(org, branch, params),
    do:
      with_query(
        "/admin/companies/#{org}",
        Map.merge(Map.take(params, ["return_q"]), %{"tab" => "branches", "branch" => branch})
      )

  def organization_tab(id, tab, params) do
    query = params |> Map.take(["return_q"]) |> Map.put("tab", tab)
    with_query("/admin/companies/#{id}", query)
  end

  def organization_edit_path(id, params) do
    query = params |> Map.take(["return_q"]) |> Map.merge(%{"tab" => "profile", "edit" => "1"})
    with_query("/admin/companies/#{id}", query)
  end

  def counterparties_path(params, query \\ %{}) do
    with_query("/admin/counterparties", Map.merge(counterparties_list_params(params), query))
  end

  def counterparty_path(id, params, query \\ %{}) do
    origin = if params["from"] in ~w(edit view), do: %{"from" => params["from"]}, else: %{}

    with_query(
      "/admin/counterparties/#{id}",
      params |> counterparties_list_params() |> Map.merge(origin) |> Map.merge(query)
    )
  end
end

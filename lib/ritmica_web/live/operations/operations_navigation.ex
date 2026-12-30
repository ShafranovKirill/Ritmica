defmodule RitmicaWeb.OperationsNavigation do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.NavigationItems
  alias RitmicaWeb.JournalPaths

  @client_list_filters ~w(q sort cursor page_ref)
  @crm_origin_filters Enum.map(@client_list_filters, &("clients_" <> &1))

  defp localized_sections(),
    do: [
      {:clients, NavigationItems.label(:clients)},
      {:notifications, NavigationItems.label(:notifications)},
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

  def crm_origin(filters) do
    for {key, value} <- Map.take(filters, @client_list_filters),
        into: %{"from_clients" => "1"},
        do: {"clients_" <> key, value}
  end

  def crm_origin_params(%{"from_clients" => "1"} = params),
    do: Map.take(params, ["from_clients" | @crm_origin_filters])

  def crm_origin_params(_), do: %{}

  def crm_origin_keys, do: ["from_clients" | @crm_origin_filters]

  def crm_return(org, %{id: branch}, %{"from_clients" => "1"} = params) do
    if Keyword.has_key?(sections(org), :clients) do
      filters =
        for key <- @client_list_filters,
            value = params["clients_" <> key],
            is_binary(value),
            into: %{},
            do: {key, value}

      path(org.id, :clients, branch, filters)
    end
  end

  def crm_return(_, _, _), do: nil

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

  def window_post_available?(org), do: waitlist_available?(org)

  def waitlist_available?(org),
    do: manager?(org) and Ritmica.Permissions.available?(org, :waitlist)

  def available_sections(org) do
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

  def manager?(org), do: org.role in [:admin, :owner]
end

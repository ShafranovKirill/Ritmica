defmodule RitmicaWeb.OperationsNavigation do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.JournalPaths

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

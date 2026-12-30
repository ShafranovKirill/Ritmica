defmodule RitmicaWeb.ReportNavigation do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.NavigationItems
  alias Ritmica.Permissions
  alias RitmicaWeb.NetworkWorkspace
  @period_keys ~w(starts_on ends_on)
  @analytics_keys ~w(series detail status source)
  @network_reports [:network_report, :network_analytics, :staff_analytics]
  defp localized_sections(),
    do: [
      branch_report: NavigationItems.label(:branch_report),
      network_report: gettext("Сводка компании"),
      payroll_calculation: gettext("Рассчитать вознаграждение"),
      payroll_rules: gettext("Правила расчёта"),
      payroll_history: gettext("История расчётов")
    ]

  def sections(%{role: role, enabled_blocks: blocks} = org) do
    cond do
      :reports_and_payroll not in blocks ->
        []

      Permissions.own_only?(org) ->
        if Permissions.available?(org, :personal_stats),
          do: [personal_stats: NavigationItems.label(:personal_stats)],
          else: []

      role == :owner ->
        if payroll_enabled?(),
          do: localized_sections(),
          else: Keyword.take(localized_sections(), [:branch_report, :network_report])

      role == :admin and Permissions.available?(org, :reports) ->
        Keyword.take(localized_sections(), [:branch_report])

      true ->
        []
    end
  end

  def sections(_), do: []

  def payroll_enabled?, do: Application.get_env(:ritmica, :payroll_workspace_enabled, false)

  def path(org, section, branch, params \\ %{})

  def path(org, :network_report, branch, _params),
    do: NetworkWorkspace.path(org, :overview, branch)

  def path(org, section, branch, params) when section in [:network_analytics, :staff_analytics],
    do: NetworkWorkspace.path(org, section, branch, params)

  def path(org, :payroll_rules, branch, params),
    do: NetworkWorkspace.path(org, :payroll_rules, branch, params)

  def path(org, section, branch, params) do
    base = "/panel/companies/#{org}/reports/#{section}"
    params = if branch, do: Map.put(params, "branch", branch), else: params
    if map_size(params) == 0, do: base, else: base <> "?" <> Plug.Conn.Query.encode(params)
  end

  def navigation_sections(org),
    do: Enum.split_with(sections(org), &analytics_section?(elem(&1, 0)))

  def navigation_params(_, :network_report, _), do: %{}

  def navigation_params(from, to, params) do
    cond do
      from == :staff_analytics and to == :staff_analytics ->
        Map.take(params, ["branches", "performer" | @period_keys])

      from in @network_reports and to in @network_reports and
          (from == :staff_analytics or to == :staff_analytics) ->
        Map.take(params, ["branches" | @period_keys])

      from in @network_reports and to in @network_reports ->
        Map.take(params, ["branches" | @period_keys ++ @analytics_keys])

      analytics_section?(from) and analytics_section?(to) ->
        Map.take(params, @period_keys ++ @analytics_keys)
        |> then(fn kept ->
          if to == :branch_report and kept["detail"] == "renewals",
            do: Map.delete(kept, "detail"),
            else: kept
        end)

      true ->
        %{}
    end
  end

  defp analytics_section?(section),
    do: section in [:personal_stats, :branch_report | @network_reports]
end

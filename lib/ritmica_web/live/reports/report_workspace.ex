defmodule RitmicaWeb.ReportWorkspace do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  use Phoenix.Component
  import Phoenix.LiveView, only: [push_patch: 2, push_navigate: 2, redirect: 2]
  import RitmicaWeb.AdminFields, only: [id: 1, options: 1, booking_price: 2]

  alias Ritmica.{Organizations, Permissions, Reports, Workplace}
  alias RitmicaWeb.{FilterBar, NetworkWorkspace}

  defp localized_sections(),
    do: [
      branch_report: gettext("Отчёт по филиалу"),
      network_report: gettext("Сводка организации"),
      payroll_calculation: gettext("Рассчитать вознаграждение"),
      payroll_rules: gettext("Правила расчёта"),
      payroll_history: gettext("История расчётов")
    ]

  @period_keys ~w(starts_on ends_on)
  @analytics_keys ~w(series detail status source)
  @network_reports [:network_report, :network_analytics, :staff_analytics]

  def sections(%{role: role, enabled_blocks: blocks} = org) do
    cond do
      :reports_and_payroll not in blocks ->
        []

      Permissions.own_only?(org) ->
        if Permissions.available?(org, :personal_stats),
          do: [personal_stats: gettext("Моя статистика")],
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

  defp payroll_enabled?, do: Application.get_env(:ritmica, :payroll_workspace_enabled, false)

  def path(org, section, branch, params \\ %{})

  def path(org, :network_report, branch, _params),
    do: NetworkWorkspace.path(org, :overview, branch)

  def path(org, section, branch, params) when section in [:network_analytics, :staff_analytics],
    do: NetworkWorkspace.path(org, section, branch, params)

  def path(org, :payroll_rules, branch, params),
    do: NetworkWorkspace.path(org, :payroll_rules, branch, params)

  def path(org, section, branch, params) do
    base = "/admin/organizations/#{org}/reports/#{section}"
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

  def event(socket, event, params, load, command, reset) do
    case access(socket) do
      {:ok, context} ->
        if socket.assigns.data && socket.assigns.data.org.id == context.org.id do
          command.(event, params, socket, context)
        else
          refresh(socket, load)
        end

      _ ->
        socket |> reset.() |> refresh(load)
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, error: gettext("Ошибка соединения. Повторите запрос."))
  end

  defp access(socket) do
    %{actor: actor, work_token: token, params: params} = socket.assigns
    org_id = id(params["org"])

    with {:ok, %{account_id: ^actor}} <- Workplace.authenticate(token, "staff"),
         {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id)),
         {:ok, branches} <- Organizations.list_branches(actor, org.id) do
      case scope(org, branches, params, socket.assigns.live_action) do
        {:ok, %{section: section} = context} when section in @network_reports ->
          with {:ok, all} <- Organizations.list_branches(actor, org.id, :network_reports),
               do:
                 {:ok,
                  Map.merge(context, %{
                    org: Map.put(org, :working_branches, branches),
                    branches: all,
                    working_branches: branches
                  })}

        result ->
          result
      end
    else
      nil -> {:error, :forbidden}
      error -> error
    end
  end

  defp scope(org, branches, %{"section" => "network_report"} = params, action) do
    branch = NetworkWorkspace.source(branches, params["branch"])

    cond do
      NetworkWorkspace.reports?(org) ->
        {:ok,
         %{
           org: org,
           section: :network_report,
           title: gettext("Сводка"),
           branches: branches,
           branch: branch
         }}

      action == :network_overview and org.role == :owner ->
        {:fallback,
         NetworkWorkspace.path(org.id, :branches, NetworkWorkspace.return_context(branch, params))}

      true ->
        {:error, :block_disabled}
    end
  end

  defp scope(org, branches, params, action)
       when action in [:network_analytics, :staff_analytics] do
    if NetworkWorkspace.reports?(org) do
      title =
        if action == :network_analytics,
          do: gettext("Аналитика организации"),
          else: gettext("Аналитика сотрудников")

      {:ok,
       %{
         org: org,
         section: action,
         title: title,
         branches: branches,
         branch: NetworkWorkspace.source(branches, params["branch"])
       }}
    else
      {:error, :block_disabled}
    end
  end

  defp scope(%{role: :owner} = org, branches, %{"section" => "payroll_rules"} = params, _) do
    if payroll_enabled?() and NetworkWorkspace.reports?(org) do
      branch = NetworkWorkspace.source(branches, params["branch"])

      {:ok,
       %{
         org: org,
         section: :payroll_rules,
         title: gettext("Правила расчёта"),
         branches: branches,
         branch: branch
       }}
    else
      {:error, :block_disabled}
    end
  end

  defp scope(org, branches, params, _) do
    with {section, title} <-
           Enum.find(sections(org), fn {key, _} -> to_string(key) == params["section"] end),
         true <-
           (section != :personal_stats or branches != []) || {:error, :staff_profile_required},
         {:ok, branch} <- select_branch(branches, params["branch"]) do
      {:ok, %{org: org, section: section, title: title, branches: branches, branch: branch}}
    else
      nil -> {:error, :forbidden}
      error -> error
    end
  end

  defp select_branch(branches, nil), do: {:ok, List.first(branches)}

  defp select_branch(branches, raw) do
    case Enum.find(branches, &(&1.id == id(raw))) do
      nil -> {:error, :not_found}
      branch -> {:ok, branch}
    end
  end

  def refresh(socket, load) do
    case access(socket) do
      {:ok, context} ->
        {data, error} = load.(socket.assigns.actor, context, socket.assigns.params)
        assign(socket, data: data, load_error: error)

      {:error, :unauthenticated} ->
        socket |> assign(data: nil, load_error: nil) |> redirect(to: "/admin/sign-in")

      {:fallback, target} ->
        socket |> assign(data: nil, load_error: nil) |> push_navigate(to: target, replace: true)

      {:error, reason} ->
        assign(socket, data: nil, load_error: message(reason))
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, data: nil, load_error: gettext("Ошибка загрузки. Повторите запрос."))
  end

  def load(actor, %{section: :network_report} = context, params, content) do
    today = local_today(List.first(context.branches)) |> Date.to_iso8601()

    data =
      Map.merge(context, %{filters: %{"starts_on" => today, "ends_on" => today}, content: nil})

    case content.(actor, data, params) do
      {:ok, result} -> {%{data | content: result}, nil}
      {:error, reason} -> {data, message(reason)}
    end
  end

  def load(actor, context, params, content) do
    date_branch =
      if network_report?(context.section),
        do: List.first(context.branches),
        else: context.branch

    today = local_today(date_branch)

    start =
      if context.section in [:branch_report, :network_analytics, :staff_analytics] and
           not Map.has_key?(params, "ends_on"),
         do: Date.add(today, -29),
         else: today

    default = %{
      "starts_on" => Date.to_iso8601(start),
      "ends_on" => Date.to_iso8601(today)
    }

    period = text_fields(params, @period_keys)
    filters = Map.merge(default, period)
    data = Map.merge(context, %{filters: filters, content: nil})

    cond do
      period != Map.take(params, @period_keys) ->
        {data, message(:invalid_period)}

      context.section == :personal_stats || date_branch ||
          (network_report?(context.section) && Map.has_key?(params, "branches")) ->
        case content.(actor, data, params) do
          {:ok, result} -> {Map.put(data, :content, result), nil}
          {:error, reason} -> {data, message(reason)}
        end

      true ->
        {data, nil}
    end
  end

  def selected_ids(data, params) do
    case params["branches"] do
      nil -> Enum.map(data.branches, & &1.id)
      ids when is_list(ids) -> Enum.map(ids, &id/1)
      _ -> []
    end
  end

  def dates(params) do
    with {:ok, start} <- date(params["starts_on"]),
         {:ok, stop} <- date(params["ends_on"]),
         {:ok, _} <- Reports.validate_period(start, stop) do
      {:ok, start, stop}
    else
      _ -> {:error, :invalid_period}
    end
  end

  defp date(raw) when is_binary(raw), do: Date.from_iso8601(raw)
  defp date(_), do: :error

  def local_today(nil), do: Date.utc_today()
  def local_today(branch), do: Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), branch)

  def filters(params, socket, %{section: section} = context) do
    params =
      case params["branches"] do
        ["current"] -> Map.put(params, "branches", socket.assigns.params["branches"])
        _ -> params
      end

    with {:ok, branch} <- filter_branch(section, context, params),
         {:ok, _, _} <- dates(params),
         :ok <- validate_branches(section, params, context) do
      filters =
        Map.merge(
          Map.take(socket.assigns.params, @analytics_keys),
          Map.take(params, @period_keys)
        )

      filters =
        if network_report?(section) && params["branches"] != ["all"],
          do: Map.put(filters, "branches", params["branches"]),
          else: filters

      filters =
        if section == :staff_analytics and params["performer"] not in [nil, ""],
          do: Map.put(filters, "performer", params["performer"]),
          else: filters

      push_patch(socket, to: path(context.org.id, section, branch && branch.id, filters))
    else
      {:error, reason} ->
        assign(socket,
          error: message(reason),
          draft:
            Map.merge(text_fields(params, ["branch", "performer" | @period_keys]), %{
              "branches" => params["branches"] || []
            })
        )
    end
  end

  defp filter_branch(section, context, _) when section in @network_reports,
    do: {:ok, context.branch}

  defp filter_branch(:branch_report, context, _), do: {:ok, context.branch}

  defp filter_branch(_, context, params),
    do: select_branch(context.branches, params["branch"] || "")

  defp validate_branches(section, %{"branches" => ["all"]}, %{branches: [_ | _]})
       when section in @network_reports,
       do: :ok

  defp validate_branches(section, params, context) when section in @network_reports do
    ids = selected_ids(context, params)
    allowed = MapSet.new(context.branches, & &1.id)

    if is_list(params["branches"]) and ids != [] and MapSet.subset?(MapSet.new(ids), allowed),
      do: :ok,
      else: {:error, :branches_required}
  end

  defp validate_branches(_, _, _), do: :ok

  def network_report?(section), do: section in @network_reports

  defp branch_choice(data, params) do
    ids = params["branches"] |> List.wrap() |> MapSet.new(&id/1)
    allowed = MapSet.new(data.branches, & &1.id)

    case MapSet.to_list(ids) do
      [branch] ->
        if MapSet.member?(allowed, branch), do: {branch, []}, else: {"all", []}

      [_, _ | _] ->
        if ids != allowed and MapSet.subset?(ids, allowed) do
          {"current", [{gettext("Выбрано (%{count})", count: MapSet.size(ids)), "current"}]}
        else
          {"all", []}
        end

      _ ->
        {"all", []}
    end
  end

  def message(:invalid_period),
    do:
      gettext(
        "Укажите период до 366 дней включительно. Дата окончания должна быть не раньше начала."
      )

  def message(:staff_profile_required),
    do:
      gettext(
        "Чтобы увидеть свою статистику, попросите владельца привязать ваш аккаунт к карточке сотрудника."
      )

  def message(:report_changed),
    do: gettext("Данные изменились во время загрузки. Повторите запрос.")

  def message(:branches_required), do: gettext("Выберите хотя бы один доступный филиал.")
  def message(:invalid_rule), do: gettext("Выберите правило, действующее весь расчётный период.")
  def message(:invalid_adjustments), do: gettext("Проверьте список премий и штрафов.")

  def message(reason) when reason in [:forbidden, :not_found, :block_disabled],
    do: gettext("Раздел или филиал недоступен.")

  def message(_), do: gettext("Не удалось выполнить запрос. Повторите попытку.")

  def target(data, params \\ %{}),
    do: path(data.org.id, data.section, data.branch && data.branch.id, params)

  def period_link(data), do: Map.take(data.filters, @period_keys)

  def text_fields(params, fields),
    do: params |> Map.take(fields) |> Map.filter(fn {_, value} -> is_binary(value) end)

  def money(minor, currency) when minor < 0, do: "−" <> booking_price(abs(minor), currency)
  def money(minor, currency), do: booking_price(minor, currency)

  attr(:actor, :integer, required: true)
  attr(:work_token, :string, required: true)
  attr(:data, :map, required: true)
  attr(:error, :string, required: true)
  attr(:params, :map, required: true)
  slot(:inner_block, required: true)

  slot(:header, required: true)

  def shell(assigns) do
    ~H"""
    <div id="reports-screen" class="admin-screen" phx-hook="AdminForms">
    <div class="work-shell">
    <RitmicaWeb.WorkplaceSidebar.sidebar
      actor={@actor}
      work_token={@work_token}
      organization={@data && @data.org}
      branch={@data && @data.branch}
      branches={if @data, do: @data[:working_branches] || @data.branches, else: []}
      section={if @data, do: @data.section, else: :organizations}
      network={@data && (network_report?(@data.section) || @data.section == :payroll_rules)}
      report_params={@params}
    />
    <div class="work-workspace">
      {render_slot(@header)}
      <main class="work-main admin-main admin-stack report-main">
        <RitmicaWeb.WorkplaceControls.loading />
        <p :if={@error} class="work-alert" role="alert">{@error}</p>
        <.link :if={!@data} navigate="/admin" class="work-button work-outline">{gettext("В рабочий кабинет")}</.link>
        {render_slot(@inner_block)}
      </main>
    </div>
    </div>
    </div>
    """
  end

  attr(:branch, :map, required: true)
  attr(:section, :atom, required: true)
  attr(:data, :map, required: true)
  attr(:draft, :map, required: true)
  attr(:params, :map, required: true)

  def filter_form(assigns) do
    ~H"""
    <% network = network_report?(@section) %>
    <% available = if network, do: @data.branches != [], else: @branch != nil %>
    <p :if={!available && @section != :payroll_rules} class="work-empty">{gettext("Нет доступных филиалов.")}</p>
    <FilterBar.form :if={available && @section != :payroll_rules} id="report-filters" phx-submit="filters" class="work-card">
      <% filters = if @section == :payroll_calculation, do: @data.filters, else: Map.merge(@data.filters, @draft) %>
      <% {choice, extra_options} = branch_choice(@data, Map.merge(@params, @draft)) %>
      <FilterBar.branch :if={network} name="branches[]" branches={@data.branches}
        value={choice} all_value="all" extra_options={extra_options} required />
      <FilterBar.branch :if={!network && @section != :branch_report} branches={@data.branches}
        value={filters["branch"] || @branch.id} include_all={false} required />
      <FilterBar.period :if={@section != :payroll_calculation} id="report-period"
        from={filters["starts_on"]} to={filters["ends_on"]}
        time_zone={if network, do: hd(@data.branches).time_zone, else: @branch.time_zone} required />
      <RitmicaWeb.FilterBar.select id="report-filters-performer" staff={get_in(@data, [:content, :performers]) || []} :if={@section == :staff_analytics} name="performer" label={gettext("Сотрудник")}
        value={@draft["performer"] || @params["performer"] || ""}
        options={[{gettext("Все сотрудники"), ""} | options(get_in(@data, [:content, :performers]) || [])]} />
      <input :for={key <- (if @section == :payroll_calculation, do: ["starts_on", "ends_on"], else: [])}
        type="hidden" name={key} value={filters[key]} />
      <RitmicaWeb.WorkplaceControls.loading class="report-loading" label={gettext("Обновление отчёта")} />
      <SaladUI.Button.button class="work-button work-primary" phx-disable-with={gettext("Загружаем…")}>
        {if @section == :payroll_calculation, do: gettext("Выбрать филиал"), else: gettext("Показать")}
      </SaladUI.Button.button>
    </FilterBar.form>
    """
  end
end

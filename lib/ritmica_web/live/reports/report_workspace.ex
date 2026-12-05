defmodule RitmicaWeb.ReportWorkspace do
  @moduledoc false

  use Phoenix.Component
  import Phoenix.LiveView, only: [push_patch: 2, redirect: 2]
  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1, booking_price: 2]

  alias Ritmica.{Organizations, Reports, Workplace}

  @sections [
    branch_report: "Отчёт по филиалу",
    network_report: "Сводка организации",
    payroll_calculation: "Рассчитать вознаграждение",
    payroll_rules: "Правила расчёта",
    payroll_history: "История расчётов"
  ]
  @period_keys ~w(starts_on ends_on)
  @analytics_keys ~w(series detail status source)

  def sections(%{role: role, enabled_blocks: blocks}) when role in [:owner, :admin] do
    cond do
      :reports_and_payroll not in blocks -> []
      role == :admin -> Keyword.take(@sections, [:branch_report])
      true -> @sections
    end
  end

  def sections(_), do: []

  def path(org, section, branch, params \\ %{}) do
    base = "/admin/organizations/#{org}/reports/#{section}"
    params = if branch, do: Map.put(params, "branch", branch), else: params
    if map_size(params) == 0, do: base, else: base <> "?" <> Plug.Conn.Query.encode(params)
  end

  def navigation_sections(org),
    do: Enum.split_with(sections(org), &analytics_section?(elem(&1, 0)))

  def navigation_params(from, to, params) do
    cond do
      from == :network_report and to == :network_report ->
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

  defp analytics_section?(section), do: section in [:branch_report, :network_report]

  defp payroll_section?(section),
    do: section in [:payroll_calculation, :payroll_rules, :payroll_history]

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
      assign(socket, error: "Ошибка соединения. Повторите запрос.")
  end

  defp access(socket) do
    %{actor: actor, work_token: token, params: params} = socket.assigns
    org_id = id(params["org"])

    with {:ok, %{account_id: ^actor}} <- Workplace.authenticate(token, "staff"),
         {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id)),
         {section, title} <-
           Enum.find(sections(org), fn {key, _} -> to_string(key) == params["section"] end),
         {:ok, branches} <- Organizations.list_branches(actor, org.id),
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

      {:error, reason} ->
        assign(socket, data: nil, load_error: message(reason))
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, data: nil, load_error: "Ошибка загрузки. Повторите запрос.")
  end

  def load(actor, context, params, content) do
    today = local_today(context.branch)

    default = %{
      "starts_on" => to_string(Date.beginning_of_month(today)),
      "ends_on" => to_string(today)
    }

    filters = Map.merge(default, text_fields(params, @period_keys))
    data = Map.merge(context, %{filters: filters, content: nil})

    if context.branch do
      case content.(actor, data, params) do
        {:ok, result} -> {Map.put(data, :content, result), nil}
        {:error, reason} -> {data, message(reason)}
      end
    else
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
    branch =
      if section == :network_report,
        do: context.branch && context.branch.id,
        else: id(params["branch"])

    with {:ok, %{id: bid}} <- select_branch(context.branches, to_string(branch)),
         {:ok, _, _} <- dates(params),
         :ok <- validate_branches(section, params, context) do
      filters =
        Map.merge(
          Map.take(socket.assigns.params, @analytics_keys),
          Map.take(params, @period_keys)
        )

      filters =
        if section == :network_report,
          do: Map.put(filters, "branches", params["branches"]),
          else: filters

      push_patch(socket, to: path(context.org.id, section, bid, filters))
    else
      {:error, reason} ->
        assign(socket,
          error: message(reason),
          draft:
            Map.merge(text_fields(params, ["branch" | @period_keys]), %{
              "branches" => params["branches"] || []
            })
        )
    end
  end

  defp validate_branches(:network_report, params, context) do
    ids = selected_ids(context, params)
    allowed = MapSet.new(context.branches, & &1.id)

    if is_list(params["branches"]) and ids != [] and MapSet.subset?(MapSet.new(ids), allowed),
      do: :ok,
      else: {:error, :branches_required}
  end

  defp validate_branches(_, _, _), do: :ok

  def message(:invalid_period),
    do: "Укажите период до 366 дней включительно. Дата окончания должна быть не раньше начала."

  def message(:report_changed), do: "Данные изменились во время загрузки. Повторите запрос."

  def message(:branches_required), do: "Выберите хотя бы один доступный филиал."
  def message(:invalid_rule), do: "Выберите правило, действующее весь расчётный период."
  def message(:invalid_adjustments), do: "Проверьте список премий и штрафов."

  def message(reason) when reason in [:forbidden, :not_found, :block_disabled],
    do: "Раздел или филиал недоступен."

  def message(_), do: "Не удалось выполнить запрос. Повторите попытку."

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

  def shell(assigns) do
    ~H"""
    <div id="reports-screen" class="admin-screen" phx-hook="AdminForms">
    <div class="work-shell">
    <RitmicaWeb.WorkplaceSidebar.sidebar
      actor={@actor}
      work_token={@work_token}
      organization={@data && @data.org}
      branch={@data && @data.branch}
      branches={if @data, do: @data.branches, else: []}
      section={if @data, do: @data.section, else: :organizations}
      report_params={@params}
    />
    <div class="work-workspace">
      <main class="work-main admin-main admin-stack report-main">
        <div class="work-loading" role="status">Загружаем данные…</div>
        <p :if={@error} class="work-alert" role="alert">{@error}</p>
        <.link :if={!@data} navigate="/admin" class="work-inline-link">К организациям</.link>
        {render_slot(@inner_block)}
      </main>
    </div>
    </div>
    </div>
    """
  end

  attr(:organization, :map, required: true)
  attr(:branch_id, :integer, required: true)
  attr(:section, :atom, required: true)
  attr(:params, :map, required: true)

  def tabs(assigns) do
    {analytics, payroll} = navigation_sections(assigns.organization)

    assigns =
      assign(assigns, tabs: if(payroll_section?(assigns.section), do: payroll, else: analytics))

    ~H"""
    <nav class="work-tabs" aria-label={if payroll_section?(@section), do: "Расчёт зарплат", else: "Аналитика"}>
      <.link :for={{item, title} <- @tabs}
        patch={path(@organization.id, item, @branch_id, navigation_params(@section, item, @params))}
        aria-current={if item == @section, do: "page"}>{title}</.link>
    </nav>
    """
  end

  attr(:branch, :map, required: true)
  attr(:section, :atom, required: true)
  attr(:data, :map, required: true)
  attr(:draft, :map, required: true)
  attr(:params, :map, required: true)

  def filter_form(assigns) do
    ~H"""
          <p :if={!@branch && @section != :payroll_rules} class="work-empty">Нет доступных филиалов.</p>
          <form :if={@branch && @section != :payroll_rules} id="report-filters" phx-submit="filters" class="work-card admin-card admin-stack">
            <% filters = if @section == :payroll_calculation, do: @data.filters, else: Map.merge(@data.filters, @draft) %>
            <div class="report-filters">
              <.field :if={@section != :network_report} name="branch" label="Филиал" type="select"
                value={filters["branch"] || @branch.id} options={options(@data.branches)} required />
              <.field :if={@section != :payroll_calculation} label="С" name="starts_on" type="date" value={filters["starts_on"]} required />
              <.field :if={@section != :payroll_calculation} label="По" name="ends_on" type="date" value={filters["ends_on"]} required />
              <input :for={key <- (if @section == :payroll_calculation, do: ["starts_on", "ends_on"], else: [])}
                type="hidden" name={key} value={filters[key]} />
              <span class="report-loading work-hint" role="status">Обновляем отчёт…</span>
              <button class="work-button work-primary" phx-disable-with="Загружаем…">
                {if @section == :payroll_calculation, do: "Выбрать филиал", else: "Показать"}
              </button>
            </div>
            <fieldset :if={@section == :network_report} class="report-branches">
              <legend>Филиалы</legend>
              <label :for={item <- @data.branches} class="report-branch-option">
                <input type="checkbox" name="branches[]" value={item.id}
                  checked={item.id in selected_ids(@data, Map.merge(@params, @draft))} />
                {item.name}
              </label>
            </fieldset>
            <p class="work-hint">
              {if @section == :network_report, do: "Период считается по местному времени каждого филиала.", else: "Часовой пояс филиала · #{@branch.time_zone}"}
            </p>
          </form>

    """
  end
end

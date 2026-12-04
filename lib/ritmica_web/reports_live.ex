defmodule RitmicaWeb.ReportsLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1, booking_price: 2]

  alias Ritmica.{Catalog, Organizations, Payroll, Reports, Workplace}
  alias RitmicaWeb.AdminFields

  @sections [
    branch_report: "Отчёт по филиалу",
    network_report: "Сводка организации",
    payroll_calculation: "Рассчитать вознаграждение",
    payroll_rules: "Правила расчёта",
    payroll_history: "История расчётов"
  ]
  @statuses [
    confirmed: "Подтверждённые",
    completed: "Завершённые",
    no_show: "Неявки",
    cancelled: "Отменённые"
  ]
  @adjustment_kinds [{"Премия", "bonus"}, {"Штраф", "penalty"}]
  @payroll_fields ~w(performer starts_on ends_on rule base currency)
  @period_keys ~w(starts_on ends_on)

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

  @impl true
  def mount(_, _, socket), do: {:ok, socket}

  @impl true
  def handle_params(params, _, socket) do
    {:noreply, socket |> assign(params: params) |> reset() |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket),
    do: {:noreply, socket |> reset() |> refresh()}

  @impl true
  def handle_event(event, params, socket) do
    socket =
      case access(socket) do
        {:ok, context} ->
          if socket.assigns.data && socket.assigns.data.org.id == context.org.id do
            command(event, params, socket, context)
          else
            refresh(socket)
          end

        _ ->
          socket |> reset() |> refresh()
      end

    {:noreply, socket}
  rescue
    DBConnection.ConnectionError ->
      {:noreply, assign(socket, error: "Ошибка соединения. Повторите запрос.")}
  end

  defp reset(socket) do
    assign(socket,
      draft: %{},
      preview: nil,
      error: nil,
      errors: %{},
      notice: nil,
      next_adjustment: 0
    )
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

  defp refresh(socket) do
    case access(socket) do
      {:ok, context} ->
        {data, error} = load(socket.assigns.actor, context, socket.assigns.params)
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

  defp load(actor, %{section: :payroll_rules, org: org} = context, _) do
    case Payroll.rules(actor, org.id) do
      {:ok, rules} -> {Map.put(context, :rules, rules), nil}
      {:error, reason} -> {nil, message(reason)}
    end
  end

  defp load(actor, context, params) do
    today = local_today(context.branch)

    default = %{
      "starts_on" => to_string(Date.beginning_of_month(today)),
      "ends_on" => to_string(today)
    }

    filters = Map.merge(default, text_fields(params, @period_keys))
    data = Map.merge(context, %{filters: filters, content: nil})

    if context.branch do
      case content(actor, data, params) do
        {:ok, result} -> {Map.put(data, :content, result), nil}
        {:error, reason} -> {data, message(reason)}
      end
    else
      {data, nil}
    end
  end

  defp content(actor, %{section: :payroll_calculation} = data, _) do
    with {:ok, performers} <- Catalog.branch_performers(actor, data.org.id, data.branch.id),
         {:ok, rules} <- Payroll.rules(actor, data.org.id) do
      {:ok, %{performers: performers, rules: rules}}
    end
  end

  defp content(actor, data, params) do
    %{org: org, branch: branch} = data

    with {:ok, start, stop} <- dates(data.filters) do
      case data.section do
        :branch_report ->
          Reports.branch(actor, org.id, branch.id, start, stop)

        :network_report ->
          ids = selected_ids(data, params)
          Reports.network(actor, org.id, start, stop, ids)

        :payroll_history ->
          with {:ok, statements} <- Payroll.history(actor, org.id, branch.id, start, stop),
               {:ok, performers} <- Catalog.list_performers(actor, org.id) do
            names = Map.new(performers, &{&1.id, &1.name})
            {:ok, %{statements: statements, names: names}}
          end
      end
    end
  end

  defp selected_ids(data, params) do
    case params["branches"] do
      nil -> Enum.map(data.branches, & &1.id)
      ids when is_list(ids) -> Enum.map(ids, &id/1)
      _ -> []
    end
  end

  defp dates(params) do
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

  defp local_today(nil), do: Date.utc_today()
  defp local_today(branch), do: Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), branch)

  defp command("filters", params, socket, %{section: section} = context)
       when section in [:branch_report, :network_report, :payroll_history, :payroll_calculation] do
    branch =
      if section == :network_report,
        do: context.branch && context.branch.id,
        else: id(params["branch"])

    with {:ok, %{id: bid}} <- select_branch(context.branches, to_string(branch)),
         {:ok, _, _} <- dates(params),
         :ok <- validate_branches(section, params, context) do
      filters = Map.take(params, @period_keys)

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

  defp command("edit-payroll", params, socket, %{section: :payroll_calculation}) do
    draft = payroll_draft(params)

    if draft == socket.assigns.draft,
      do: socket,
      else: assign(socket, draft: draft, preview: nil, errors: %{}, notice: nil, error: nil)
  end

  defp command("adjustment", %{"kind" => kind}, socket, %{section: :payroll_calculation})
       when kind in ["bonus", "penalty"] do
    draft = calculation_draft(socket.assigns)
    index = socket.assigns.next_adjustment
    rows = Map.get(draft, "adjustments", %{})

    if map_size(rows) < 100 do
      rows = Map.put(rows, to_string(index), %{"kind" => kind})

      assign(socket,
        draft: Map.put(draft, "adjustments", rows),
        preview: nil,
        next_adjustment: index + 1,
        notice: nil
      )
    else
      assign(socket, error: "Допустимо до 100 поправок.")
    end
  end

  defp command("remove-adjustment", %{"index" => index}, socket, %{section: :payroll_calculation}) do
    draft = calculation_draft(socket.assigns)
    rows = Map.delete(Map.get(draft, "adjustments", %{}), index)

    assign(socket,
      draft: Map.put(draft, "adjustments", rows),
      preview: nil,
      errors: Map.delete(socket.assigns.errors, index),
      notice: nil
    )
  end

  defp command(
         "calculate",
         params,
         socket,
         %{section: :payroll_calculation, branch: branch} = context
       )
       when not is_nil(branch) do
    draft = payroll_draft(params)
    previous = socket.assigns.preview
    unchanged? = draft == socket.assigns.draft
    socket = assign(socket, draft: draft, preview: nil, errors: %{}, error: nil, notice: nil)

    case params["action"] do
      "record" when unchanged? and not is_nil(previous) -> record(socket, context, previous)
      "record" -> assign(socket, error: "После изменения данных рассчитайте итог заново.")
      _ -> calculate(socket, context, draft)
    end
  end

  defp command(
         "save-rule",
         params,
         %{assigns: %{params: %{"new" => "1"}}} = socket,
         %{section: :payroll_rules, org: org} = context
       ) do
    params = text_fields(params, ~w(name starts_on ends_on description))

    case Payroll.create_rule(socket.assigns.actor, org.id, params) do
      {:ok, _} ->
        push_patch(socket, to: target(context))

      {:error, %Ecto.Changeset{}} = error ->
        assign(socket, errors: AdminFields.errors(error), draft: params)

      {:error, reason} ->
        assign(socket, error: message(reason), draft: params)
    end
  end

  defp command(_, _, socket, _), do: socket

  defp validate_branches(:network_report, params, context) do
    ids = selected_ids(context, params)
    allowed = MapSet.new(context.branches, & &1.id)

    if is_list(params["branches"]) and ids != [] and MapSet.subset?(MapSet.new(ids), allowed),
      do: :ok,
      else: {:error, :branches_required}
  end

  defp validate_branches(_, _, _), do: :ok

  defp calculate(socket, context, draft) do
    actor = socket.assigns.actor

    with {:ok, start, stop} <- dates(draft),
         {:ok, performers} <- Catalog.branch_performers(actor, context.org.id, context.branch.id),
         {:ok, performer} <- selected_performer(performers, draft),
         {:ok, rules} <- Payroll.rules(actor, context.org.id),
         {:ok, rule_id} <- selected_rule(rules, draft["rule"], start, stop),
         {:ok, adjustments} <- adjustment_inputs(draft["adjustments"]),
         base = AdminFields.amount_minor(draft["base"]),
         currency = normalize_currency(draft["currency"]),
         {:ok, items, total} <- Payroll.preview(base, currency, adjustments) do
      assign(socket,
        preview: %{
          start: start,
          stop: stop,
          performer: performer,
          rule_id: rule_id,
          base: base,
          currency: currency,
          adjustments: adjustments,
          items: items["items"],
          total: total
        }
      )
    else
      {:error, errors} when is_map(errors) ->
        assign(socket, errors: errors)

      {:error, reason} ->
        assign(socket,
          errors: payroll_errors(reason),
          error: if(payroll_errors(reason) == %{}, do: message(reason))
        )
    end
  end

  defp record(socket, context, preview) do
    case Payroll.record(
           socket.assigns.actor,
           context.org.id,
           context.branch.id,
           preview.performer,
           preview.start,
           preview.stop,
           preview.base,
           preview.currency,
           preview.adjustments,
           preview.rule_id
         ) do
      {:ok, statement} ->
        assign(socket,
          preview: preview,
          notice: "Расчёт сохранён. Ревизия #{statement.revision}."
        )

      {:error, reason} ->
        assign(socket, error: message(reason))
    end
  end

  defp selected_performer(performers, draft) do
    selected = id(draft["performer"])

    if Enum.any?(performers, &(&1.id == selected)),
      do: {:ok, selected},
      else: {:error, :invalid_performer}
  end

  defp selected_rule(_, raw, _, _) when raw in ["", nil], do: {:ok, nil}

  defp selected_rule(rules, raw, start, stop) do
    selected = id(raw)

    if Enum.any?(rules, &(&1.id == selected and Payroll.rule_applies?(&1, start, stop))),
      do: {:ok, selected},
      else: {:error, :invalid_rule}
  end

  defp normalize_currency(raw) when is_binary(raw), do: raw |> String.trim() |> String.upcase()
  defp normalize_currency(_), do: nil

  defp adjustment_inputs(nil), do: {:ok, []}

  defp adjustment_inputs(rows) when is_map(rows) and map_size(rows) <= 100 do
    {items, errors} =
      Enum.map_reduce(adjustment_rows(rows), %{}, fn {index, row}, errors ->
        amount = AdminFields.amount_minor(row["amount"])
        reason = if is_binary(row["reason"]), do: String.trim(row["reason"]), else: ""
        kind = %{"bonus" => :bonus, "penalty" => :penalty}[row["kind"]]

        invalid =
          %{}
          |> maybe_error("kind", is_nil(kind), "Выберите вид поправки.")
          |> maybe_error(
            "amount",
            is_nil(amount) or amount == 0,
            "Введите положительную сумму, до двух знаков после запятой."
          )
          |> maybe_error(
            "reason",
            not Ritmica.CRM.valid_text?(reason, 200),
            "Укажите причину длиной до 200 символов."
          )

        item = %{kind: kind, amount_minor: amount, reason: reason}
        {item, if(invalid == %{}, do: errors, else: Map.put(errors, index, invalid))}
      end)

    if errors == %{}, do: {:ok, items}, else: {:error, errors}
  end

  defp adjustment_inputs(_), do: {:error, :invalid_adjustments}

  defp maybe_error(errors, field, true, message), do: Map.put(errors, field, message)
  defp maybe_error(errors, _, false, _), do: errors

  defp payroll_errors(:invalid_period), do: %{"ends_on" => message(:invalid_period)}

  defp payroll_errors(:invalid_base),
    do: %{"base" => "Введите сумму от нуля, до двух знаков после запятой."}

  defp payroll_errors(:invalid_currency),
    do: %{"currency" => "Укажите трёхбуквенный код валюты, например RUB."}

  defp payroll_errors(:invalid_performer), do: %{"performer" => "Выберите сотрудника филиала."}
  defp payroll_errors(:invalid_rule), do: %{"rule" => message(:invalid_rule)}
  defp payroll_errors(_), do: %{}

  defp message(:invalid_period),
    do: "Укажите период до 366 дней включительно. Дата окончания должна быть не раньше начала."

  defp message(:branches_required), do: "Выберите хотя бы один доступный филиал."
  defp message(:invalid_rule), do: "Выберите правило, действующее весь расчётный период."
  defp message(:invalid_adjustments), do: "Проверьте список премий и штрафов."

  defp message(reason) when reason in [:forbidden, :not_found, :block_disabled],
    do: "Раздел или филиал недоступен."

  defp message(_), do: "Не удалось выполнить запрос. Повторите попытку."

  defp target(data, params \\ %{}),
    do: path(data.org.id, data.section, data.branch && data.branch.id, params)

  defp period_link(data), do: Map.take(data.filters, @period_keys)

  defp text_fields(params, fields),
    do: params |> Map.take(fields) |> Map.filter(fn {_, value} -> is_binary(value) end)

  defp payroll_draft(params) do
    rows =
      case params["adjustments"] do
        rows when is_map(rows) ->
          Map.new(
            Enum.filter(rows, fn {key, row} ->
              is_binary(key) and Regex.match?(~r/\A[0-9]{1,4}\z/, key) and is_map(row)
            end),
            fn {key, row} ->
              {key, text_fields(row, ~w(kind amount reason))}
            end
          )

        _ ->
          %{}
      end

    Map.put(text_fields(params, @payroll_fields), "adjustments", rows)
  end

  defp calculation_draft(%{draft: draft, data: data}),
    do: Map.merge(Map.put(data.filters, "currency", "RUB"), draft)

  defp adjustment_rows(rows) when is_map(rows),
    do: Enum.sort_by(rows, fn {index, _} -> Integer.parse(index) end)

  defp adjustment_rows(_), do: []

  defp statuses, do: @statuses
  defp adjustment_kinds, do: @adjustment_kinds

  attr(:title, :string, required: true)
  attr(:value, :any, required: true)
  attr(:hint, :string, default: nil)

  defp metric(assigns) do
    ~H"""
    <section class="work-card admin-card report-metric">
      <h3>{@title}</h3>
      <strong>{@value}</strong>
      <small :if={@hint} class="work-hint">{@hint}</small>
    </section>
    """
  end

  attr(:base, :integer, required: true)
  attr(:total, :integer, required: true)
  attr(:currency, :string, required: true)
  attr(:items, :list, required: true)

  defp payroll_breakdown(assigns) do
    sums = assigns.items |> Enum.group_by(& &1["kind"], & &1["amount_minor"])

    assigns =
      assign(assigns,
        bonuses: Enum.sum(sums["bonus"] || []),
        penalties: Enum.sum(sums["penalty"] || [])
      )

    ~H"""
    <dl class="report-breakdown">
      <div><dt>Исходная сумма</dt><dd>{money(@base, @currency)}</dd></div>
      <div><dt>Премии</dt><dd>{money(@bonuses, @currency)}</dd></div>
      <div><dt>Штрафы</dt><dd>{money(@penalties, @currency)}</dd></div>
      <div class="payroll-total"><dt>Итого</dt><dd>{money(@total, @currency)}</dd></div>
    </dl>
    """
  end

  defp total_visits(report), do: Enum.sum(Map.values(report.visits))

  defp percent(nil), do: "Нет данных"

  defp percent(ratio) do
    ratio
    |> Decimal.mult(100)
    |> Decimal.round(1)
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
    |> String.replace(".", ",")
    |> Kernel.<>(" %")
  end

  defp money(minor, currency) when minor < 0, do: "−" <> booking_price(abs(minor), currency)
  defp money(minor, currency), do: booking_price(minor, currency)

  defp net(revenue) when map_size(revenue) == 0, do: "Нет данных"

  defp net(revenue) do
    revenue
    |> Enum.sort()
    |> Enum.map_join(" · ", fn {currency, row} -> money(row.net_minor, currency) end)
  end

  defp label_branch(data, id), do: Enum.find_value(data.branches, &(&1.id == id && &1.name))
  defp performer_name(content, id), do: Map.get(content.names, id, "Сотрудник №#{id}")
end

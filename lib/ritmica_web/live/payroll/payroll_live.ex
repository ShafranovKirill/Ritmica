defmodule RitmicaWeb.PayrollLive do
  @moduledoc false

  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1]
  import RitmicaWeb.ReportWorkspace
  alias RitmicaWeb.{AdminFields, ReportWorkspace}

  alias Ritmica.{Catalog, Payroll}

  @adjustment_kinds [{"Премия", "bonus"}, {"Штраф", "penalty"}]
  @payroll_fields ~w(performer starts_on ends_on rule base currency)

  @impl true
  def mount(_, _, socket), do: {:ok, socket}

  @impl true
  def handle_params(params, _, socket) do
    params = Map.put(params, "section", to_string(socket.assigns.live_action))
    {:noreply, socket |> assign(params: params) |> reset() |> refresh(&load/3)}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket),
    do: {:noreply, socket |> reset() |> refresh(&load/3)}

  @impl true
  def handle_event(event, params, socket),
    do: {:noreply, ReportWorkspace.event(socket, event, params, &load/3, &command/4, &reset/1)}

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

  defp load(actor, %{section: :payroll_rules, org: org} = context, _) do
    case Payroll.rules(actor, org.id) do
      {:ok, rules} -> {Map.put(context, :rules, rules), nil}
      {:error, reason} -> {nil, message(reason)}
    end
  end

  defp load(actor, context, params), do: ReportWorkspace.load(actor, context, params, &content/3)

  defp content(actor, %{section: :payroll_calculation} = data, _) do
    with {:ok, performers} <- Catalog.branch_performers(actor, data.org.id, data.branch.id),
         {:ok, rules} <- Payroll.rules(actor, data.org.id) do
      {:ok, %{performers: performers, rules: rules}}
    end
  end

  defp content(actor, %{section: :payroll_history} = data, _) do
    %{org: org, branch: branch} = data

    with {:ok, start, stop} <- dates(data.filters),
         {:ok, statements} <- Payroll.history(actor, org.id, branch.id, start, stop),
         {:ok, performers} <- Catalog.list_performers(actor, org.id) do
      {:ok, %{statements: statements, names: Map.new(performers, &{&1.id, &1.name})}}
    end
  end

  defp command("filters", params, socket, %{section: section} = context)
       when section in [:payroll_calculation, :payroll_history],
       do: filters(params, socket, context)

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

  defp adjustment_kinds, do: @adjustment_kinds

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

  defp performer_name(content, id), do: Map.get(content.names, id, "Сотрудник №#{id}")
end

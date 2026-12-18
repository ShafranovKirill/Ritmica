defmodule RitmicaWeb.PayrollLive.Calculation do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  use Phoenix.Component
  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1]

  import RitmicaWeb.ReportNavigation, only: [path: 4]

  import RitmicaWeb.ReportWorkspace,
    only: [dates: 1, message: 1, money: 2, text_fields: 2]

  alias Ritmica.Payroll
  alias RitmicaWeb.AdminFields

  defp localized_adjustment_kinds(),
    do: [{gettext("Премия"), "bonus"}, {gettext("Штраф"), "penalty"}]

  @payroll_fields ~w(performer starts_on ends_on rule base currency)

  defstruct draft: %{}, preview: nil, error: nil, errors: %{}, notice: nil, next_adjustment: 0

  embed_templates("calculation.html")

  attr(:state, __MODULE__, required: true)
  attr(:data, :map, required: true)

  def form(assigns), do: calculation(assigns)

  def event(state, "edit-payroll", params, _, _) do
    draft = payroll_draft(params)

    if draft == state.draft,
      do: state,
      else: struct!(state, draft: draft, preview: nil, errors: %{}, notice: nil, error: nil)
  end

  def event(state, "adjustment", %{"kind" => kind}, _, context)
      when kind in ["bonus", "penalty"] do
    draft = calculation_draft(state, context.filters)
    index = state.next_adjustment
    rows = Map.get(draft, "adjustments", %{})

    if map_size(rows) < 100 do
      rows = Map.put(rows, to_string(index), %{"kind" => kind})

      struct!(state,
        draft: Map.put(draft, "adjustments", rows),
        preview: nil,
        next_adjustment: index + 1,
        notice: nil
      )
    else
      struct!(state, error: gettext("Допустимо до 100 поправок."))
    end
  end

  def event(state, "remove-adjustment", %{"index" => index}, _, context) do
    draft = calculation_draft(state, context.filters)
    rows = Map.delete(Map.get(draft, "adjustments", %{}), index)

    struct!(state,
      draft: Map.put(draft, "adjustments", rows),
      preview: nil,
      errors: Map.delete(state.errors, index),
      notice: nil
    )
  end

  def event(state, "calculate", params, actor, %{branch: branch} = context)
      when not is_nil(branch) do
    draft = payroll_draft(params)
    previous = state.preview
    unchanged? = draft == state.draft
    state = struct!(state, draft: draft, preview: nil, errors: %{}, error: nil, notice: nil)

    case params["action"] do
      "record" when unchanged? and not is_nil(previous) ->
        record(state, actor, context, previous)

      "record" ->
        struct!(state, error: gettext("После изменения данных рассчитайте итог заново."))

      _ ->
        calculate(state, actor, context, draft)
    end
  end

  def event(state, _, _, _, _), do: state

  defp calculate(state, actor, context, draft) do
    with {:ok, start, stop} <- dates(draft),
         {:ok, performers} <-
           Ritmica.Scheduling.journal_performers(
             actor,
             context.org.id,
             context.branch.id,
             :history
           ),
         {:ok, performer} <- selected_performer(performers, draft),
         {:ok, rules} <- Payroll.rules(actor, context.org.id),
         {:ok, rule_id} <- selected_rule(rules, draft["rule"], start, stop),
         {:ok, adjustments} <- adjustment_inputs(draft["adjustments"]),
         base = AdminFields.amount_minor(draft["base"]),
         currency = normalize_currency(draft["currency"]),
         {:ok, items, total} <- Payroll.preview(base, currency, adjustments) do
      struct!(state,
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
        struct!(state, errors: errors)

      {:error, reason} ->
        struct!(state,
          errors: payroll_errors(reason),
          error: if(payroll_errors(reason) == %{}, do: message(reason))
        )
    end
  end

  defp record(state, actor, context, preview) do
    case Payroll.record(
           actor,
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
        struct!(state,
          preview: preview,
          notice:
            gettext("Расчёт сохранён. Ревизия %{statement_revision}.",
              statement_revision: statement.revision
            )
        )

      {:error, reason} ->
        struct!(state, error: message(reason))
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
          |> maybe_error("kind", is_nil(kind), gettext("Выберите вид поправки."))
          |> maybe_error(
            "amount",
            is_nil(amount) or amount == 0,
            gettext("Введите положительную сумму, до двух знаков после запятой.")
          )
          |> maybe_error(
            "reason",
            not Ritmica.CRM.valid_text?(reason, 200),
            gettext("Укажите причину длиной до 200 символов.")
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
    do: %{"base" => gettext("Введите сумму от нуля, до двух знаков после запятой.")}

  defp payroll_errors(:invalid_currency),
    do: %{"currency" => gettext("Укажите трёхбуквенный код валюты, например RUB.")}

  defp payroll_errors(:invalid_performer),
    do: %{"performer" => gettext("Выберите сотрудника локации.")}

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

  defp calculation_draft(state, filters),
    do: Map.merge(Map.put(filters, "currency", "RUB"), state.draft)

  defp adjustment_rows(rows) when is_map(rows),
    do: Enum.sort_by(rows, fn {index, _} -> Integer.parse(index) end)

  defp adjustment_rows(_), do: []

  defp adjustment_kinds, do: localized_adjustment_kinds()

  attr(:base, :integer, required: true)
  attr(:total, :integer, required: true)
  attr(:currency, :string, required: true)
  attr(:items, :list, required: true)

  def payroll_breakdown(assigns) do
    sums = assigns.items |> Enum.group_by(& &1["kind"], & &1["amount_minor"])

    assigns =
      assign(assigns,
        bonuses: Enum.sum(sums["bonus"] || []),
        penalties: Enum.sum(sums["penalty"] || [])
      )

    ~H"""
    <dl class="report-breakdown">
      <div><dt>{gettext("Исходная сумма")}</dt><dd>{money(@base, @currency)}</dd></div>
      <div><dt>{gettext("Премии")}</dt><dd>{money(@bonuses, @currency)}</dd></div>
      <div><dt>{gettext("Штрафы")}</dt><dd>{money(@penalties, @currency)}</dd></div>
      <div class="payroll-total"><dt>{gettext("Итого")}</dt><dd>{money(@total, @currency)}</dd></div>
    </dl>
    """
  end
end

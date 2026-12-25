defmodule RitmicaWeb.GrowthLive.SegmentForm do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.AdminFields, only: [id: 1]
  alias RitmicaWeb.AdminFields
  import RitmicaWeb.GrowthLive.Fields, only: [label: 2]

  @criteria ~w(visit_state inactive_days name branch_id category_id stage tag last_visit_from last_visit_until pass_status turnover_min turnover_max currency marketing_consent)
  def keys, do: @criteria

  def visit_options do
    [
      {gettext("Любые"), ""},
      {gettext("Не было посещений"), "never"},
      {gettext("Один визит"), "once"},
      {gettext("Два визита и больше"), "repeat"},
      {gettext("Есть будущая запись"), "upcoming"},
      {gettext("Нет будущей записи"), "no_upcoming"}
    ]
  end

  def pass_options do
    [
      {gettext("Любой"), ""},
      {gettext("Действует"), "active"},
      {gettext("Закончился"), "ended"},
      {gettext("Не было"), "never"}
    ]
  end

  def segment_fields(%{"turnover" => turnover} = filters) do
    filters
    |> Map.delete("turnover")
    |> Map.put("currency", turnover["currency"])
    |> Map.put("turnover_min", decimal_amount(turnover["min_minor"]))
    |> Map.put("turnover_max", decimal_amount(turnover["max_minor"]))
  end

  def segment_fields(filters), do: filters

  def editor?(%{section: :segments, org: %{role: :owner}, selected: selected}, params),
    do: params["new"] == "1" or (params["new"] == "edit" and selected != nil)

  def editor?(_, _), do: false

  def summary(fields, data, stages) do
    fields = nonempty(fields)

    [
      fields["name"] && gettext("Имя содержит «%{name}»", name: fields["name"]),
      fields["visit_state"] && label(visit_options(), fields["visit_state"]),
      fields["inactive_days"] &&
        gettext("С последнего визита от %{days} дн.", days: fields["inactive_days"]),
      fields["last_visit_from"] &&
        gettext("Последний визит с %{date}", date: fields["last_visit_from"]),
      fields["last_visit_until"] &&
        gettext("Последний визит по %{date}", date: fields["last_visit_until"]),
      fields["branch_id"] &&
        gettext("Локация в карточке · %{name}",
          name: label(AdminFields.options(data.branches), fields["branch_id"])
        ),
      fields["category_id"] &&
        gettext("Категория · %{name}",
          name: label(AdminFields.options(data.categories), fields["category_id"])
        ),
      fields["stage"] &&
        gettext("Этап карточки · %{stage}", stage: label(stages, fields["stage"])),
      fields["tag"] && gettext("Тег · %{tag}", tag: fields["tag"]),
      fields["pass_status"] &&
        gettext("Абонемент · %{status}", status: label(pass_options(), fields["pass_status"])),
      turnover_summary(fields),
      fields["marketing_consent"] && gettext("Есть согласие на рассылку")
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp turnover_summary(fields) do
    if fields["turnover_min"] || fields["turnover_max"] do
      gettext("Оборот · %{min}–%{max} %{currency}",
        min: fields["turnover_min"] || "…",
        max: fields["turnover_max"] || "…",
        currency: fields["currency"] || "RUB"
      )
    end
  end

  def decimal_amount(minor), do: RitmicaWeb.Values.decimal(minor)

  def criteria(params) do
    with {:ok, turnover} <- turnover_filter(params),
         :ok <- date_bound(params, "last_visit_from"),
         :ok <- date_bound(params, "last_visit_until"),
         true <-
           params["last_visit_from"] in [nil, ""] or params["last_visit_until"] in [nil, ""] or
             params["last_visit_from"] <= params["last_visit_until"] do
      criteria =
        Map.take(params, @criteria -- ~w(turnover_min turnover_max currency)) |> nonempty()

      parse_criteria(Map.merge(criteria, turnover))
    else
      false -> {:error, :invalid_period}
      error -> error
    end
  end

  defp date_bound(params, field) do
    with value when value not in [nil, ""] <- params[field],
         {:error, _} <- Date.from_iso8601(value) do
      {:error, {:invalid_date, field}}
    else
      _ -> :ok
    end
  end

  defp turnover_filter(params) do
    case {params["turnover_min"], params["turnover_max"]} do
      {lo, hi} when lo in [nil, ""] and hi in [nil, ""] ->
        {:ok, %{}}

      {lo, hi} ->
        with lo when is_integer(lo) <- AdminFields.amount_minor(lo),
             hi when is_integer(hi) and hi >= lo <- AdminFields.amount_minor(hi) do
          {:ok,
           %{
             "turnover" => %{
               "currency" => params["currency"],
               "min_minor" => lo,
               "max_minor" => hi
             }
           }}
        else
          _ -> {:error, :invalid_turnover}
        end
    end
  end

  defp parse_criteria(criteria) do
    criteria
    |> Enum.reduce_while({:ok, %{}}, fn
      {key, raw}, {:ok, acc} when key in ["category_id", "branch_id", "inactive_days"] ->
        raw = if is_integer(raw), do: Integer.to_string(raw), else: raw

        if value = id(raw),
          do: {:cont, {:ok, Map.put(acc, key, value)}},
          else: {:halt, {:error, {:invalid_field, key}}}

      {"marketing_consent", value}, {:ok, acc} when value in ["true", true] ->
        {:cont, {:ok, Map.put(acc, "marketing_consent", true)}}

      {key, value}, {:ok, acc} ->
        {:cont, {:ok, Map.put(acc, key, value)}}
    end)
  end

  def nonempty(params), do: Map.reject(params, fn {_, v} -> v in [nil, ""] end)
end

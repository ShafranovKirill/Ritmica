defmodule RitmicaWeb.GrowthLive.SegmentForm do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.AdminFields, only: [id: 1]
  alias RitmicaWeb.AdminFields

  @criteria ~w(visit_state inactive_days name branch_id category_id stage tag last_visit_from last_visit_until pass_status turnover_min turnover_max currency)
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

  def decimal_amount(minor), do: RitmicaWeb.Values.decimal(minor)

  def criteria(params) do
    with {:ok, turnover} <- turnover_filter(params),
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
        if value = id(raw),
          do: {:cont, {:ok, Map.put(acc, key, value)}},
          else: {:halt, {:error, :invalid_input}}

      {key, value}, {:ok, acc} ->
        {:cont, {:ok, Map.put(acc, key, value)}}
    end)
  end

  def nonempty(params), do: Map.reject(params, fn {_, v} -> v in [nil, ""] end)
end

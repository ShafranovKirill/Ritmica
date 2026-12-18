defmodule RitmicaWeb.WorkScheduleLive.SchedulePaths do
  @moduledoc false
  def month_value(date), do: "#{date.year}-#{String.pad_leading(to_string(date.month), 2, "0")}"

  def path(data, params) do
    query =
      Map.merge(Map.take(data.query, ["journal"]), params)
      |> Enum.reject(fn {_key, value} -> value in [nil, "", []] end)
      |> Enum.map(fn {key, value} ->
        {key, if(is_list(value), do: Enum.join(value, ","), else: value)}
      end)
      |> URI.encode_query()

    base = "/panel/companies/#{data.org.id}/locations/#{data.branch.id}/work-schedule"
    if query == "", do: base, else: base <> "?" <> query
  end

  def mode_path(data, mode) do
    data.query
    |> Map.put("mode", if(mode == :actual, do: "actual"))
    |> then(&path(data, &1))
  end

  def selected_query(data, date) do
    Map.merge(data.query, %{"date" => Date.to_iso8601(date), "month" => month_value(date)})
  end

  def view_path(data, "week") do
    date =
      if data.view == "month" and month_value(data.anchor) != month_value(data.month),
        do: data.month,
        else: data.anchor

    path(data, selected_query(data, date) |> Map.put("view", "week"))
  end

  def view_path(data, "month") do
    date = if data.view == "week", do: data.anchor, else: data.month
    path(data, selected_query(data, date) |> Map.put("view", "month"))
  end

  def period_path(%{view: "week"} = data, offset) do
    path(data, selected_query(data, Date.add(data.anchor, offset * 7)))
  end

  def period_path(data, offset) do
    path(data, selected_query(data, Date.shift(data.month, month: offset)))
  end
end

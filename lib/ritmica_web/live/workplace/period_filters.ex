defmodule RitmicaWeb.PeriodFilters do
  @moduledoc false

  def default(params, zone, from, to) do
    if params["all_dates"] == "1" or Map.has_key?(params, from) or Map.has_key?(params, to) do
      params
    else
      today = zone |> DateTime.now!() |> DateTime.to_date() |> Date.to_iso8601()
      Map.merge(params, %{from => today, to => today})
    end
  end

  def preserve_clear(filters, values, from, to) do
    if values[from] == "" and values[to] == "",
      do: Map.put(filters, "all_dates", "1"),
      else: filters
  end
end

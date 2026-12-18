defmodule RitmicaWeb.FinanceLive.TransactionForm do
  @moduledoc false
  import RitmicaWeb.AdminFields, only: [id: 1]
  def integer("0"), do: 0
  def integer(value), do: id(value)

  def policy(%{"enabled" => "on"} = v) do
    with late when is_integer(late) <- integer(v["late"]),
         no_show when is_integer(no_show) <- integer(v["no_show"]) do
      {:ok, %{late_refund_percent: late, no_show_refund_percent: no_show}}
    else
      _ -> {:error, :invalid_input}
    end
  end

  def policy(_), do: {:ok, nil}

  def filters(values) do
    values
    |> Map.take(~w(from until status customer actor operation source sort))
    |> Map.reject(fn {_, v} -> v == "" end)
    |> RitmicaWeb.PeriodFilters.preserve_clear(values, "from", "until")
  end
end

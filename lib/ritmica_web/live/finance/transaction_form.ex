defmodule RitmicaWeb.FinanceLive.TransactionForm do
  @moduledoc false
  import RitmicaWeb.AdminFields, only: [id: 1]
  def integer("0"), do: 0
  def integer(value), do: id(value)

  # Existing refund rates belong to the refund settings and must survive this toggle.
  def policy(%{"enabled" => "on"}), do: {:ok, %{}}
  def policy(%{"enabled" => "off"}), do: {:ok, nil}
  def policy(_), do: {:error, :invalid_input}

  def filters(values) do
    values
    |> Map.take(~w(from until status customer actor operation source sort))
    |> Map.reject(fn {_, v} -> v == "" end)
    |> RitmicaWeb.PeriodFilters.preserve_clear(values, "from", "until")
  end
end

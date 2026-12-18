defmodule Ritmica.ReportMetrics do
  @moduledoc false
  def validate_period(%Date{} = start, %Date{} = stop) do
    if Date.diff(stop, start) in 0..365,
      do: {:ok, Date.range(start, stop)},
      else: {:error, :invalid_period}
  end

  def ratio(_, 0), do: nil
  def ratio(top, bottom), do: Decimal.div(Decimal.new(top), Decimal.new(bottom))
end

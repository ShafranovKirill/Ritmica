defmodule Ritmica.Payments.Providers do
  @moduledoc "Resolve the store adapter independently of its behaviour."
  def adapter(store) do
    Application.get_env(:ritmica, :payment_adapters, %{})
    |> Map.get(store.provider, Ritmica.Payments.YooKassa)
  end
end

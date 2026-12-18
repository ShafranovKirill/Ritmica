defmodule Ritmica.Payments.Provider do
  @moduledoc "Provider calls run outside the database transaction. Results are verified on application."

  @type operation :: :payment | :refund | :receipt
  @callback create(operation(), struct(), String.t(), map()) :: {:ok, map()} | {:error, term()}
  @callback fetch(operation(), struct(), String.t()) :: {:ok, map()} | {:error, term()}
  @callback event(map()) :: {:ok, map()} | {:error, term()}
end

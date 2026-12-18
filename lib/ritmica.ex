defmodule Ritmica do
  @moduledoc "Release checks used by migration and installation scripts."
  def readiness do
    case Ritmica.Operations.Readiness.status() do
      :ready -> :ok
      :unavailable -> :error
    end
  end
end

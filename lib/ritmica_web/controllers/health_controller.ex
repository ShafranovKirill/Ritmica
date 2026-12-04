defmodule RitmicaWeb.HealthController do
  use Phoenix.Controller, formats: [:json]

  def ready(conn, _params) do
    case Ritmica.readiness() do
      :ok -> json(conn, %{status: "ready"})
      :error -> conn |> put_status(:service_unavailable) |> json(%{status: "unavailable"})
    end
  end
end

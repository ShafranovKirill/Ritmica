defmodule RitmicaWeb.HealthController do
  use Phoenix.Controller, formats: [:json]

  def address(conn, _) do
    conn = conn |> fetch_query_params() |> put_resp_header("cache-control", "no-store")

    case Ritmica.SiteAddresses.probe_permanent(conn.host, conn.query_params["nonce"]) do
      {:ok, proof} ->
        conn |> put_resp_header("x-ritmica-address-proof", proof) |> send_resp(204, "")

      :error ->
        send_resp(conn, 404, "")
    end
  end

  def ready(conn, _params) do
    case Ritmica.Operations.Readiness.status() do
      :ready -> json(conn, %{status: "ready"})
      :unavailable -> conn |> put_status(:service_unavailable) |> json(%{status: "unavailable"})
    end
  end
end

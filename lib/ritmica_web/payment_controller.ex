defmodule RitmicaWeb.PaymentController do
  use Phoenix.Controller, formats: [:json]

  def webhook(conn, %{"token" => token} = params) do
    case Ritmica.Payments.webhook(token, Map.delete(params, "token")) do
      {:ok, _} -> send_resp(conn, 200, "")
      _ -> send_resp(conn, 400, "")
    end
  end

  def status(conn, %{"reference" => reference}) do
    conn =
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")

    case Ritmica.Payments.status(reference) do
      {:ok, result} -> json(conn, %{data: result})
      _ -> conn |> put_status(404) |> json(%{error: :not_found})
    end
  end
end

defmodule RitmicaWeb.PaymentController do
  use Phoenix.Controller, formats: [:json]

  def webhook(conn, %{"token" => token} = params) do
    case Ritmica.Payments.webhook(token, Map.delete(params, "token")) do
      {:ok, _} -> send_resp(conn, 200, "")
      _ -> send_resp(conn, 400, "")
    end
  end

  def status(conn, %{"reference" => reference} = params) do
    conn =
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")

    browser? = Enum.any?(get_req_header(conn, "accept"), &String.contains?(&1, "text/html"))

    case Ritmica.Payments.status(reference) do
      {:ok, result} when browser? ->
        {path, content} = Ritmica.Payments.booking_form_context(result.payment_reference)
        locale = RitmicaWeb.PublicPage.locale(params["lang"], content)
        path = if path && locale == "en", do: path <> "?lang=en", else: path

        body =
          RitmicaWeb.PublicPage.payment_status(%{
            payment: result,
            booking_path: path,
            locale: locale
          })

        html(conn, Phoenix.HTML.Safe.to_iodata(body))

      {:ok, result} ->
        json(conn, %{data: result})

      _ ->
        conn |> put_status(404) |> json(%{error: :not_found})
    end
  end
end

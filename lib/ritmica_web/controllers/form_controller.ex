defmodule RitmicaWeb.FormController do
  @moduledoc false
  use Phoenix.Controller, formats: [:json, :html]
  alias Ritmica.PublicBooking

  import RitmicaWeb.PublicFormRequest,
    only: [serve: 3, serve: 4, response: 2, effective_origin: 2, origin_without_path: 1]

  @selection ~w(branch_id service_id performer_id session_id starts_at)
  @preselection_headers "authorization, content-type, idempotency-key"

  def show(conn, params) do
    html? = Enum.any?(get_req_header(conn, "accept"), &String.contains?(&1, "text/html"))
    reply = if html?, do: &page_response(&1, &2, html_mode(params["embed"])), else: &response/2

    serve(
      conn,
      params,
      fn conn, {slug, _} = form ->
        conn = vary_accept(conn)
        mode = if html?, do: html_mode(params["embed"]), else: Map.get(params, "mode", "page")

        # CSP enforces the full ancestor chain. Embedded page rendering uses the
        # browser's referrer when available so a denied origin also gets an explanation.
        origin =
          if html?,
            do: frame_origin(conn),
            else: effective_origin(conn, slug) || params["embed_origin"]

        policy_mode = if html?, do: if(origin, do: "inline", else: "page"), else: mode

        result =
          PublicBooking.form(
            form,
            policy_mode,
            origin,
            Map.take(params, @selection),
            params["invite"]
          )

        reply.(conn, result)
      end,
      reply
    )
  end

  def availability(conn, params),
    do: serve(conn, params, &response(&1, PublicBooking.availability(&2, params)))

  def preflight(conn, params) do
    serve(conn, params, fn conn, _ ->
      conn
      |> put_resp_header("access-control-allow-methods", "GET, POST, OPTIONS")
      |> put_resp_header("access-control-allow-headers", @preselection_headers)
      |> send_resp(204, "")
    end)
  end

  defp frame_origin(conn) do
    case {get_req_header(conn, "sec-fetch-dest"), get_req_header(conn, "referer")} do
      {["iframe"], [referrer]} ->
        origin = origin_without_path(referrer)
        own = conn |> Plug.Conn.request_url() |> origin_without_path()
        if origin != own, do: origin

      _ ->
        nil
    end
  end

  defp html_mode(mode) when mode in ~w(inline modal groups), do: mode
  defp html_mode(_), do: "page"

  defp page_response(conn, {:ok, form}, mode) do
    api = conn.request_path
    body = RitmicaWeb.PublicPage.document(%{form: form, api: api, mode: mode})
    conn |> vary_accept() |> html(Phoenix.HTML.Safe.to_iodata(body))
  end

  defp page_response(conn, {:error, reason}, _) do
    {status, message} =
      case reason do
        :origin_forbidden -> {403, "Этот сайт не разрешён для встраивания формы."}
        :invalid_preselection -> {422, "Услуга, специалист или филиал по этой ссылке недоступны."}
        _ -> {404, "Онлайн-запись сейчас недоступна."}
      end

    conn
    |> vary_accept()
    |> put_status(status)
    |> html(
      "<!doctype html><html lang=ru><meta charset=utf-8><title>Онлайн-запись</title><p>#{message}</p></html>"
    )
  end

  defp vary_accept(conn), do: put_resp_header(conn, "vary", "Accept, Origin")
end

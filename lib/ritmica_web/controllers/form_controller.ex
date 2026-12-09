defmodule RitmicaWeb.FormController do
  @moduledoc false
  use Phoenix.Controller, formats: [:json, :html]
  alias Ritmica.PublicBooking

  import RitmicaWeb.PublicFormRequest,
    only: [
      serve: 3,
      serve: 4,
      response: 2,
      effective_origin: 1,
      own_origin?: 2,
      origin_without_path: 1,
      frame_ancestors: 2
    ]

  @selection ~w(branch_id service_id performer_id session_id starts_at)
  @preselection_headers "authorization, content-type, idempotency-key"

  def show(conn, params) do
    html? = Enum.any?(get_req_header(conn, "accept"), &String.contains?(&1, "text/html"))
    reply = if html?, do: &page_response(&1, &2, html_mode(params["embed"])), else: &response/2

    serve(
      conn,
      params,
      fn conn, form ->
        conn = vary_accept(conn)
        mode = if html?, do: html_mode(params["embed"]), else: Map.get(params, "mode", "page")

        # CSP enforces the full ancestor chain. Embedded page rendering uses the
        # browser's referrer when available so a denied origin also gets an explanation.
        origin =
          if html?,
            do: frame_origin(conn),
            else: effective_origin(conn) || params["embed_origin"]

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

  def catalog(conn, params) do
    serve(conn, params, fn conn, form ->
      result =
        Ritmica.Publication.with_form(form, fn org, _, content ->
          with {:ok, catalog} <- Ritmica.Publication.PublishedForm.catalog(org, content) do
            catalog_view(catalog, content, params)
          end
        end)

      response(conn, result)
    end)
  end

  def catalog_view(catalog, %{"form_type" => type}, %{"format" => "compact"})
      when type in ~w(classic custom) do
    {:ok, Ritmica.Publication.PublishedForm.compact_catalog(catalog)}
  end

  def catalog_view(catalog, %{"form_type" => form_type}, %{"detail" => type} = params)
      when form_type in ~w(classic custom) and type in ~w(service performer) do
    with {:ok, id} <- Ecto.Type.cast(:id, params["id"]),
         {:ok, branch} <- Ecto.Type.cast(:id, params["branch_id"]) do
      Ritmica.Publication.PublishedForm.catalog_detail(catalog, type, id, branch)
    else
      _ -> {:error, :invalid_selection}
    end
  end

  def catalog_view(catalog, _, _), do: {:ok, catalog}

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
        if not own_origin?(conn, origin), do: origin

      _ ->
        nil
    end
  end

  defp html_mode(mode) when mode in ~w(inline modal groups), do: mode
  defp html_mode(_), do: "page"

  defp page_response(conn, {:ok, form}, mode) do
    api = if conn.path_info == [], do: root_api(form), else: conn.request_path
    params = conn.query_params

    funnel_token =
      Ritmica.Publication.Funnel.issue(form, conn.path_params["booking_link"], params)

    body =
      RitmicaWeb.PublicPage.document(%{
        form: form,
        api: api,
        mode: mode,
        locale: params["lang"],
        funnel_token: funnel_token
      })

    conn
    |> frame_ancestors(form.frame_ancestors)
    |> vary_accept()
    |> html(Phoenix.HTML.Safe.to_iodata(body))
  end

  defp page_response(conn, {:error, reason}, _) do
    {status, russian, english} =
      case reason do
        :branch_closed ->
          {200, "Филиал не принимает новые записи.",
           "This location is no longer accepting bookings."}

        :temporarily_unavailable ->
          {503, "Не удалось загрузить форму. Обновите страницу для повтора.",
           "Unable to load the form. Reload the page to try again."}

        :origin_forbidden ->
          {403, "Этот сайт не разрешён для встраивания формы.",
           "This website cannot embed the booking form."}

        :invalid_preselection ->
          {422, "Услуга, специалист или филиал по этой ссылке недоступны.",
           "The service, specialist or location in this link is unavailable."}

        _ ->
          {404, "Форма записи недоступна.", "The booking form is unavailable."}
      end

    locale = RitmicaWeb.PublicPage.locale(conn.query_params["lang"], %{})

    root_unavailable? =
      conn.path_info == [] and reason in [:not_found, :block_disabled] and
        match?({:ok, _}, RitmicaWeb.PublicFormRequest.organization_slug(conn.host, nil))

    {title, message} =
      cond do
        root_unavailable? and locale == "en" ->
          {"Online booking", "Online booking is currently unavailable."}

        root_unavailable? ->
          {"Онлайн-запись", "Онлайн-запись сейчас недоступна."}

        locale == "en" ->
          {"Online booking", english}

        true ->
          {"Онлайн-запись", russian}
      end

    status =
      if root_unavailable?, do: 200, else: status

    conn
    |> put_resp_header("content-security-policy", "frame-ancestors 'none'")
    |> vary_accept()
    |> put_status(status)
    |> html(
      "<!doctype html><html lang=#{locale}><meta charset=utf-8><title>#{title}</title><p>#{message}</p></html>"
    )
  end

  defp root_api(form) do
    %URI{path: path} = URI.parse(form.url)
    slug = form.catalog.slug
    String.replace_prefix(path, "/public/" <> slug, "")
  end

  defp vary_accept(conn), do: put_resp_header(conn, "vary", "Accept, Origin")
end

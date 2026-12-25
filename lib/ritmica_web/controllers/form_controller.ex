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
      private_headers: 1,
      frame_ancestors: 2
    ]

  @selection ~w(branch_id service_id performer_id session_id starts_at)
  @preselection_headers "authorization, content-type, idempotency-key"

  # Keep the JSON contract for catalog clients. The browser validates the
  # destination through the same scoped catalog after loading the shell.
  def show(conn, %{"booking" => "1", "view" => _} = params) do
    if Enum.any?(get_req_header(conn, "accept"), &String.contains?(&1, "text/html")) do
      show(conn, Map.drop(params, ~w(view service_id performer_id)))
    else
      catalog(conn, params)
    end
  end

  def show(conn, %{"view" => _} = params), do: catalog(conn, params)

  def show(conn, params) do
    html? = Enum.any?(get_req_header(conn, "accept"), &String.contains?(&1, "text/html"))

    if html? and conn.path_info == [] and html_mode(params["embed"]) == "page" do
      show_booking_root(conn, params)
    else
      show_form(conn, params, html?)
    end
  end

  defp show_booking_root(conn, params) do
    case booking_locations(conn) do
      {:ok, %{locations: [%{primary?: false, path: path}]}} ->
        conn
        |> private_headers()
        |> vary_accept()
        |> redirect(to: path_with_locale(path, params["lang"]))

      {:ok, %{locations: [_, _ | _] = locations} = index} ->
        if Enum.all?(locations, & &1.primary?) do
          show_form(conn, params, true)
        else
          english = index.booking_english == true and params["lang"] == "en"
          company = RitmicaWeb.PublicPage.localized_item(index, english)

          rows =
            Enum.map(locations, fn row ->
              Map.update!(row, :branch, &RitmicaWeb.PublicPage.localized_item(&1, english))
            end)

          locator_page(conn, company.name, rows,
            locale: if(english, do: "en", else: "ru"),
            bilingual: index.booking_english
          )
        end

      _ ->
        show_form(conn, params, true)
    end
  end

  defp booking_locations(conn) do
    with {:ok, slug} <- RitmicaWeb.PublicFormRequest.organization_slug(conn.host, nil, false),
         do: Ritmica.Publication.booking_locations(slug)
  rescue
    DBConnection.ConnectionError -> {:error, :temporarily_unavailable}
  end

  defp path_with_locale(path, "en"), do: path <> "?lang=en"
  defp path_with_locale(path, _), do: path

  defp show_form(conn, params, html?) do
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

        case result do
          {:ok, %{catalog: _} = data} when not html? ->
            data = RitmicaWeb.PublicPage.localized_form(data, params["lang"])

            catalog =
              RitmicaWeb.PublicPage.gallery_catalog(
                data.catalog,
                RitmicaWeb.PublicPage.gallery_path(conn)
              )

            reply.(conn, {:ok, %{data | catalog: catalog}})

          _ ->
            reply.(conn, result)
        end
      end,
      reply
    )
  end

  def catalog(conn, params) do
    serve(conn, params, fn conn, form ->
      result =
        Ritmica.Publication.with_form(form, fn org, version, content ->
          with {:ok, catalog} <- Ritmica.Publication.published_catalog(org, content) do
            catalog = RitmicaWeb.PublicPage.localized_catalog(catalog, content, params["lang"])
            path = RitmicaWeb.PublicPage.gallery_path(conn)

            if Map.has_key?(params, "view") do
              with {:ok, page} <-
                     Ritmica.Publication.BookingCatalog.resolve(
                       Map.put(catalog, :organization_id, org.id),
                       content,
                       org.mode,
                       params
                     ),
                   do:
                     {:ok,
                      Map.put(
                        RitmicaWeb.PublicPage.with_map_preview_url(
                          conn,
                          RitmicaWeb.PublicPage.gallery_page(page, path)
                        ),
                        :version,
                        version
                      )}
            else
              catalog
              |> catalog_view(content, params)
              |> RitmicaWeb.PublicPage.gallery_result(params, path, %{})
            end
          end
        end)

      response(conn, result)
    end)
  end

  def map_preview(conn, params) do
    send_photo = &RitmicaWeb.StaffPhotoController.send_photo/2

    serve(
      conn,
      params,
      fn conn, form -> send_photo.(conn, Ritmica.Publication.map_preview(form, params)) end,
      send_photo
    )
  end

  def gallery_photo(conn, params) do
    serve(conn, params, {:gallery_photo, params}, fn conn, source ->
      RitmicaWeb.StaffPhotoController.send_photo(
        conn,
        Ritmica.Publication.render_gallery_photo(source)
      )
    end)
  end

  def catalog_view(catalog, %{"form_type" => type}, %{"format" => "compact"})
      when type in ~w(classic custom) do
    {:ok, Ritmica.Catalog.PublicOffers.compact_catalog(catalog)}
  end

  def catalog_view(catalog, %{"form_type" => form_type}, %{"detail" => type} = params)
      when form_type in ~w(classic custom) and type in ~w(service performer) do
    with {:ok, id} <- Ecto.Type.cast(:id, params["id"]),
         {:ok, branch} <- Ecto.Type.cast(:id, params["branch_id"]) do
      with {:ok, item, text} <-
             Ritmica.Catalog.PublicOffers.catalog_detail(catalog, type, id, branch) do
        {:ok, Map.put(item, :description_html, RitmicaWeb.StaffDescription.html(text))}
      end
    else
      _ -> {:error, :invalid_selection}
    end
  end

  def catalog_view(catalog, _, _), do: {:ok, catalog}

  def availability(conn, %{"view" => view} = params)
      when view in ["starts", "groups", "time", "week", "matches", "nearby"],
      do: serve(conn, params, {:options, params})

  def availability(conn, params),
    do: serve(conn, params, &PublicBooking.published_day(&1, &2, &3, params))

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
      Ritmica.Publication.issue_funnel_token(form, conn.path_params["booking_link"], params)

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

  defp page_response(%{path_params: %{"branch_path" => path}} = conn, {:error, reason}, "page")
       when reason in [:not_found, :branch_closed, :invalid_preselection] do
    with {:ok, slug} <- RitmicaWeb.PublicFormRequest.organization_slug(conn.host, nil, false),
         {:ok, card} <- Ritmica.Publication.unavailable_location(slug, path) do
      english = card.booking_english == true and conn.query_params["lang"] == "en"
      card = RitmicaWeb.PublicPage.localized_item(card, english)

      message =
        case {english, card.booking_visible} do
          {true, true} -> "No services available"
          {true, false} -> "Booking is currently unavailable"
          {false, true} -> "Нет доступных услуг"
          _ -> "Сейчас записаться нельзя"
        end

      locator_page(conn, card.name, [],
        message: message,
        card: card,
        locale: if(english, do: "en", else: "ru"),
        bilingual: card.booking_english
      )
    else
      _ -> page_response(conn, {:error, reason}, :fallback)
    end
  end

  defp page_response(conn, {:error, :branch_closed}, _) do
    fallback? = match?({:ok, %{locations: [_ | _]}}, booking_locations(conn))
    locator_page(conn, nil, [], closed?: true, fallback?: fallback?)
  end

  defp page_response(conn, {:error, reason}, _) do
    {status, russian, english} =
      case reason do
        :temporarily_unavailable ->
          {503, "Не удалось загрузить форму. Обновите страницу для повтора.",
           "Unable to load the form. Reload the page to try again."}

        :origin_forbidden ->
          {403, "Этот сайт не разрешён для встраивания формы.",
           "This website cannot embed the booking form."}

        :invalid_preselection ->
          {422, "Услуга, специалист или локация по этой ссылке недоступны.",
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

    locator_page(put_status(conn, status), nil, [], title: title, message: message)
  end

  defp locator_page(conn, name, locations, options) do
    locale = options[:locale] || RitmicaWeb.PublicPage.locale(conn.query_params["lang"], %{})

    body =
      RitmicaWeb.PublicPage.location_document(%{
        name: name,
        locations:
          Enum.map(
            locations,
            &Map.update!(&1, :path, fn path -> path_with_locale(path, locale) end)
          ),
        locale: locale,
        options: options,
        root: path_with_locale("/", locale)
      })

    conn
    |> private_headers()
    |> put_resp_header("content-security-policy", "frame-ancestors 'none'")
    |> vary_accept()
    |> html(Phoenix.HTML.Safe.to_iodata(body))
  end

  defp root_api(form) do
    %URI{path: path} = URI.parse(form.url)
    slug = form.catalog.slug
    String.replace_prefix(path, "/public/" <> slug, "")
  end

  defp vary_accept(conn), do: put_resp_header(conn, "vary", "Accept, Origin")
end

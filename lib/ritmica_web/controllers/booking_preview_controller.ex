defmodule RitmicaWeb.BookingPreviewController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html, :json]

  alias Ritmica.{Publication, PublicBooking, Workplace}

  alias Ritmica.Publication.{
    IndividualScenario,
    PublishedForm
  }

  alias RitmicaWeb.{BookingEmbed, FormController, PublicFormRequest, PublicPage}

  def show(conn, %{"container" => "popup"} = params) do
    case context(conn, params) do
      {:ok, _, page, content, _} ->
        query =
          Map.take(
            params,
            ~w(revision version live example target branch_id service_id performer_id lang)
          )

        url = conn.request_path <> "?" <> URI.encode_query(query)
        placement = %{"panel" => params["panel"], "language" => params["lang"]}
        locale = PublicPage.locale(params["lang"], content)
        widget = BookingEmbed.code(url, "modal", placement, content, page.id, "/work-assets")

        conn
        |> preview_headers()
        |> html("""
        <!doctype html>
        <html lang="#{locale}">
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>Ritmica</title>
          </head>
          <body class="ritmica-placement-preview">#{widget}</body>
        </html>
        """)

      _ ->
        fail(conn, 404, "Предпросмотр недоступен. Откройте актуальный черновик.")
    end
  end

  def show(conn, params) do
    case context(conn, params) do
      {:ok, org, page, content, catalog} ->
        selection =
          Map.take(params, ~w(branch_id service_id performer_id starts_at))

        case Publication.form_selection(org.id, catalog.offerings, content, selection) do
          {:ok, selection} ->
            form = %{
              form_id: page.id,
              form_type: content["form_type"] || "legacy",
              version: page.revision,
              content: PublishedForm.public_configuration(content),
              catalog: catalog,
              groups: :group_classes in org.enabled_blocks,
              group_branch_ids: Publication.booking_branches(org, content, catalog.offerings),
              preselection: selection,
              locked: IndividualScenario.locked(content),
              restricted: get_in(content, ["target_link", "mode"]) == "fixed",
              locations: IndividualScenario.locations(content, catalog.offerings),
              available_login_methods: Publication.available_login_methods(org.id, content),
              passes: :passes_and_gift_cards in org.enabled_blocks,
              prepayment: Publication.prepayment_policies(org.id, content, catalog.offerings)
            }

            media = private_path(conn, org.id, page.id)
            mode = if params["embed"] in ~w(inline modal), do: params["embed"], else: "page"

            body =
              PublicPage.document(%{
                form: form,
                api: conn.request_path,
                mode: mode,
                locale: params["lang"],
                media: media,
                preview: %{
                  version: params["version"],
                  revision: page.revision,
                  example: params["example"],
                  target: params["target"],
                  live: params["live"],
                  editor: params["editor"] == "1"
                }
              })

            conn
            |> preview_headers()
            |> html(Phoenix.HTML.Safe.to_iodata(body))

          _ ->
            fail(conn, 422, "Предложение из тестовой ссылки отсутствует в каталоге формы.")
        end

      _ ->
        fail(conn, 404, "Предпросмотр недоступен. Откройте актуальный черновик.")
    end
  end

  def catalog(conn, params) do
    result =
      with {:ok, _, _, content, catalog} <- context(conn, params) do
        FormController.catalog_view(catalog, content, params)
      end

    PublicFormRequest.response(PublicFormRequest.private_headers(conn), result)
  end

  def staff_photo(conn, params) do
    result =
      with {:ok, actor, org, form} <- actor_scope(conn, params) do
        Publication.preview_photo(actor, org, form, params, role(conn))
      end

    RitmicaWeb.StaffPhotoController.send_photo(PublicFormRequest.private_headers(conn), result)
  end

  def availability(conn, params) do
    result =
      with {:ok, org, _, content, catalog} <- context(conn, params),
           filters = Map.take(params, ~w(branch_id service_id performer_id)),
           filters =
             if(filters["performer_id"] == "any",
               do: Map.delete(filters, "performer_id"),
               else: filters
             ),
           {:ok, _} <- Publication.selection(org.id, catalog.offerings, filters) do
        PublicBooking.preview_availability(org.id, content, params)
      end

    PublicFormRequest.response(PublicFormRequest.private_headers(conn), result)
  end

  def media(conn, %{"asset" => asset, "size" => size} = params) do
    result =
      with {:ok, actor, org, form} <- actor_scope(conn, params) do
        Ritmica.Publication.private_variant(actor, org, form, asset, size, role(conn))
      end

    send_media(PublicFormRequest.private_headers(conn), result)
  end

  def published_media(conn, %{"asset" => asset, "size" => size}) do
    result =
      with {:ok, form} <- positive_id(conn.path_params["form"]),
           {:ok, org} <- PublicFormRequest.organization_slug(conn.host, conn.path_params["slug"]) do
        Ritmica.Publication.public_variant(org, form, asset, size)
      end

    send_media(PublicFormRequest.private_headers(conn), result)
  end

  defp context(conn, params) do
    with {:ok, actor, org, form} <- actor_scope(conn, params),
         {:ok, {organization, page, content, catalog}} <-
           Publication.preview_context(actor, org, form, params, role(conn)) do
      {:ok, organization, page, content, catalog}
    else
      _ -> {:error, :not_found}
    end
  end

  defp preview_headers(conn) do
    conn
    |> PublicFormRequest.private_headers()
    |> put_resp_header(
      "content-security-policy",
      "frame-ancestors 'self'; form-action 'none'; script-src 'self'; base-uri 'none'"
    )
    |> put_resp_header("x-frame-options", "SAMEORIGIN")
    |> put_root_layout(false)
  end

  defp role(conn), do: if(hd(conn.path_info) == "admin", do: :operator, else: :staff)

  defp actor_scope(conn, params) do
    purpose = Atom.to_string(role(conn))

    with {:ok, %{account_id: actor}} <-
           Workplace.authenticate(get_session(conn, "workplace_" <> purpose), purpose),
         {:ok, org} <- positive_id(params["org"]),
         {:ok, form} <- positive_id(params["form"]) do
      {:ok, actor, org, form}
    else
      _ -> {:error, :not_found}
    end
  end

  defp positive_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :not_found}
    end
  end

  defp positive_id(_), do: {:error, :not_found}

  defp private_path(conn, org, form),
    do: "/#{hd(conn.path_info)}/companies/#{org}/booking-media/#{form}"

  defp send_media(conn, {:ok, bytes}),
    do: conn |> put_resp_content_type("image/webp", nil) |> send_resp(200, bytes)

  defp send_media(conn, _), do: send_resp(conn, 404, "")

  defp fail(conn, status, message) do
    conn
    |> PublicFormRequest.private_headers()
    |> put_root_layout(false)
    |> put_status(status)
    |> html(message)
  end
end

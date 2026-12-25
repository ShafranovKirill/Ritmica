defmodule RitmicaWeb.CatalogController do
  use Phoenix.Controller, formats: [:json]

  def show(conn, %{"slug" => slug} = params) do
    catalog =
      with {:ok, ^slug} <- RitmicaWeb.PublicFormRequest.organization_slug(conn.host, slug),
           do: Ritmica.Publication.legacy_catalog(slug)

    case catalog do
      {:ok, catalog} ->
        json(
          conn,
          catalog
          |> RitmicaWeb.PublicPage.localized_catalog(%{"locale" => "ru"}, params["lang"])
          |> RitmicaWeb.PublicPage.gallery_catalog(conn.request_path)
        )

      {:error, reason} when reason in [:not_found, :block_disabled] ->
        conn |> put_status(:not_found) |> json(%{error: "not_found"})
    end
  end

  def gallery_photo(conn, %{"slug" => slug} = params) do
    source =
      with {:ok, ^slug} <- RitmicaWeb.PublicFormRequest.organization_slug(conn.host, slug),
           true <- params["kind"] in ["branch", "service"] do
        Ritmica.Publication.legacy_gallery_photo(slug, params)
      else
        _ -> {:error, :not_found}
      end

    RitmicaWeb.StaffPhotoController.send_photo(
      RitmicaWeb.PublicFormRequest.private_headers(conn),
      Ritmica.Publication.render_gallery_photo(source)
    )
  end
end

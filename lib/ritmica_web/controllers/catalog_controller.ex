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
          RitmicaWeb.PublicPage.localized_catalog(catalog, %{"locale" => "ru"}, params["lang"])
        )

      {:error, :not_found} ->
        conn |> put_status(:not_found) |> json(%{error: "not_found"})
    end
  end
end

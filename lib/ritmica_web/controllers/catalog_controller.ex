defmodule RitmicaWeb.CatalogController do
  use Phoenix.Controller, formats: [:json]

  def show(conn, %{"slug" => slug}) do
    catalog =
      case Ritmica.Publication.subdomain_slug(conn.host) do
        {:ok, tenant} when tenant != slug -> {:error, :not_found}
        _ -> Ritmica.Catalog.public_catalog(slug)
      end

    case catalog do
      {:ok, catalog} -> json(conn, catalog)
      {:error, :not_found} -> conn |> put_status(:not_found) |> json(%{error: "not_found"})
    end
  end
end

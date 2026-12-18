defmodule RitmicaWeb.StaffPhotoController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html]
  alias Ritmica.{Catalog, Publication, Workplace}
  alias RitmicaWeb.PublicFormRequest

  def admin(conn, %{"org" => raw_org, "id" => raw_id, "asset" => asset, "size" => size}) do
    conn =
      conn
      |> PublicFormRequest.private_headers()
      |> put_resp_header("cache-control", "private, no-store")

    with {:ok, session} <- Workplace.authenticate(get_session(conn, "workplace_staff"), "staff"),
         {:ok, org_id} <- positive_id(raw_org),
         {:ok, id} <- positive_id(raw_id),
         {:ok, asset_id} <- Ecto.UUID.cast(asset),
         {:ok, variant} <- variant(size),
         {:ok, %{url: url}} <-
           Catalog.staff_photo_variant(session.account_id, org_id, id, variant, asset_id) do
      redirect(conn, external: url)
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  defp variant("admin"), do: {:ok, :admin}
  defp variant("client"), do: {:ok, :client}
  defp variant(_), do: {:error, :not_found}

  def public(conn, params) do
    PublicFormRequest.serve(
      conn,
      params,
      fn conn, form ->
        send_photo(conn, Publication.staff_photo(form, params))
      end,
      &send_photo/2
    )
  end

  def send_photo(conn, {:ok, {:url, url}}), do: redirect(conn, external: url)

  def send_photo(conn, {:ok, {:webp, bytes}}),
    do: conn |> put_resp_content_type("image/webp") |> send_resp(200, bytes)

  def send_photo(conn, _), do: send_resp(conn, 404, "")

  defp positive_id(value) do
    case Ecto.Type.cast(:id, value) do
      {:ok, id} when id > 0 -> {:ok, id}
      _ -> {:error, :not_found}
    end
  end
end

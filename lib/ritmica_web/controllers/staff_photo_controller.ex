defmodule RitmicaWeb.StaffPhotoController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html]
  import Ecto.Query

  alias Ritmica.{Access, Media, Repo, Workplace}
  alias Ritmica.Catalog.Performer
  alias Ritmica.Scheduling.Scope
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
         {:ok, %{url: url}} <- admin_variant(session.account_id, org_id, id, variant, asset_id) do
      redirect(conn, external: url)
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  defp variant("admin"), do: {:ok, :admin}
  defp variant("client"), do: {:ok, :client}
  defp variant(_), do: {:error, :not_found}

  defp admin_variant(actor, org, id, variant, asset_id) do
    # A branch-visible employee is visible in the scheduling/journal UI. The
    # company owner can also view a profile that has not been assigned yet.
    Access.run(actor, org, :member, fn membership ->
      performers = from(p in Scope.performers(membership), where: p.id == ^id)

      visible =
        if membership.role == :owner do
          performers
        else
          branches = from(b in Access.branches(membership), select: b.id)

          from(p in performers,
            join: a in "performer_branches",
            on: a.organization_id == p.organization_id and a.performer_id == p.id,
            where: a.active and a.branch_id in subquery(branches),
            distinct: true
          )
        end

      if Repo.exists?(visible),
        do: Media.active_variant(org, id, variant, asset_id),
        else: {:error, :not_found}
    end)
  end

  def public(conn, params) do
    PublicFormRequest.serve(
      conn,
      params,
      fn conn, form ->
        result =
          Ritmica.Publication.with_form(form, fn org, _, content ->
            with {:ok, catalog} <- Ritmica.Publication.PublishedForm.catalog(org, content) do
              catalog_photo(org.id, catalog, params)
            end
          end)

        send_photo(conn, result)
      end,
      &send_photo/2
    )
  end

  def catalog_photo(org, catalog, params) do
    with {:ok, id} <- positive_id(params["id"]),
         {:ok, branch} <- positive_id(params["branch_id"]),
         true <-
           Enum.any?(catalog.offerings, &(&1.performer.id == id and &1.branch.id == branch)) do
      case Media.active_variant(org, id, :client) do
        {:ok, %{url: url}} ->
          {:ok, {:url, url}}

        _ ->
          # Legacy thumbnails are already normalized WebP with metadata removed.
          case Repo.one(
                 from(p in Performer,
                   where: p.organization_id == ^org and p.id == ^id,
                   select: p.thumbnail_data
                 )
               ) do
            "data:image/webp;base64," <> data ->
              with {:ok, bytes} <- Base.decode64(data), do: {:ok, {:webp, bytes}}

            _ ->
              {:error, :not_found}
          end
      end
    else
      _ -> {:error, :not_found}
    end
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

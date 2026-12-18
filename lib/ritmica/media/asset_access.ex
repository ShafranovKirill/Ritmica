defmodule Ritmica.Media.AssetAccess do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Catalog.Performer
  alias Ritmica.Media.Asset

  @preset "employee_photo"
  def preset, do: @preset

  def performer_assets(org, performer_id) do
    from(a in Asset,
      prefix: "public",
      where:
        a.organization_id == ^org and a.performer_id == ^performer_id and a.preset == ^@preset
    )
  end

  def lock_asset(org, id) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      Access.found(
        Repo.one(
          from(a in Asset, where: a.id == ^id and a.organization_id == ^org, lock: "FOR UPDATE")
        )
      )
    else
      _ -> {:error, :not_found}
    end
  end

  def lock_performer(org, performer_id, active_only \\ true)

  def lock_performer(org, performer_id, active_only) when is_integer(performer_id) do
    query =
      from(p in Performer,
        where: p.organization_id == ^org and p.id == ^performer_id,
        select_merge: %{photo_data: p.photo_data},
        lock: "FOR NO KEY UPDATE"
      )

    query = if active_only, do: where(query, [p], is_nil(p.dismissed_at)), else: query
    Access.found(Repo.one(query))
  end

  def lock_performer(_, _, _), do: {:error, :not_found}

  def verify_source(asset, %{size: size, mime_type: mime_type}) do
    if size == asset.size and mime_type == asset.mime_type,
      do: :ok,
      else: {:error, :upload_changed}
  end

  def digest(data) when is_binary(data), do: :crypto.hash(:sha256, data)
  def digest(_), do: nil

  def legacy_bytes("data:" <> data) do
    with [mime_type, encoded] <- String.split(data, ";base64,", parts: 2),
         true <- mime_type in ~w(image/jpeg image/png image/webp),
         {:ok, bytes} <- Base.decode64(encoded),
         true <- byte_size(bytes) in 1..10_000_000 do
      {:ok, mime_type, bytes}
    else
      _ -> {:error, :invalid_image}
    end
  end

  def legacy_bytes(_), do: {:error, :invalid_image}
end

defmodule Ritmica.Media do
  @moduledoc "Upload lifecycle and versioned background processing for organization photos."

  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, OrganizationStorage, Repo}
  alias Ritmica.Catalog.Performer
  alias Ritmica.Media.{Asset, Presets, Processor, Storage, Worker}

  @preset "employee_photo"

  def upload_limits(:employee_photo) do
    {:ok, preset} = Presets.fetch(:employee_photo)
    Map.take(preset, [:formats, :max_bytes])
  end

  def start_upload(actor, org, performer_id, attrs) when is_map(attrs) do
    with {:ok, preset} <- Presets.fetch(@preset),
         {:ok, mime_type, size} <- validate_source(attrs, preset),
         {:ok, crop} <- Processor.normalize_crop(value(attrs, :crop)),
         true <- Storage.configured?() do
      Access.run(actor, org, :manage, fn _ ->
        with :ok <- optional_performer(org, performer_id) do
          id = Ecto.UUID.generate()

          asset = %Asset{
            id: id,
            organization_id: org,
            actor_id: actor,
            performer_id: performer_id,
            preset: @preset,
            preset_version: preset.version,
            status: :uploading,
            mime_type: mime_type,
            size: size,
            crop: crop,
            staging_key: "companies/#{org}/uploads/#{id}/source",
            source_key: source_key(org, id, mime_type)
          }

          with {:ok, _} <- Repo.insert(asset),
               {:ok, upload} <- Storage.upload_url(asset.staging_key, mime_type, size) do
            {:ok, Map.put(upload, :id, id)}
          end
        end
      end)
    else
      false -> {:error, :storage_not_configured}
      error -> error
    end
  end

  def start_upload(_, _, _, _), do: {:error, :invalid_upload}

  def confirm_upload(actor, org, performer_id, id) do
    deadline = Storage.deadline()

    result =
      Access.run(actor, org, :manage, fn _ ->
        with {:ok, asset} <- locked_upload(actor, org, id),
             true <- asset.performer_id == performer_id do
          case asset.status do
            :uploaded -> {:ok, asset}
            :uploading -> seal_upload(asset, deadline)
            _ -> {:error, :invalid_upload}
          end
        else
          false -> {:error, :not_found}
          error -> error
        end
      end)

    case result do
      {:ok, {:seal_error, reason}} -> {:error, reason}
      other -> other
    end
  end

  defp seal_upload(asset, deadline) do
    # The browser may still hold a valid signed PUT URL. Copy the uploaded object
    # to a separate private, immutable key before acknowledging the upload.
    with {:ok, uploaded} <- Storage.head(asset.staging_key, deadline),
         :ok <- verify_source(asset, uploaded) do
      result =
        with :ok <- Storage.copy(asset.staging_key, asset.source_key, uploaded.etag, deadline),
             {:ok, sealed} <- Storage.head(asset.source_key, deadline),
             :ok <- verify_source(asset, sealed) do
          {:ok, sealed}
        end

      case result do
        {:ok, sealed} ->
          asset
          |> change(status: :uploaded, source_etag: sealed.etag)
          |> Repo.update()

        {:error, reason} ->
          # A timed-out COPY might still complete on the storage server. Retire
          # this attempt and let the usual cleanup remove its objects. Never
          # retry a COPY to this immutable destination from a mutable staging key.
          with {:ok, _} <- asset |> change(status: :superseded) |> Repo.update(),
               do: {:ok, {:seal_error, reason}}
      end
    end
  end

  def attach_upload(actor, org, performer_id, id) do
    Access.run(actor, org, :manage, fn _ ->
      with {:ok, _person} <- lock_performer(org, performer_id),
           {:ok, asset} <- locked_upload(actor, org, id),
           true <- asset.performer_id in [nil, performer_id] do
        case asset.status do
          :uploaded ->
            supersede_pending(org, performer_id)

            with {:ok, asset} <-
                   asset |> change(performer_id: performer_id, status: :pending) |> Repo.update(),
                 {:ok, _} <- enqueue(asset) do
              {:ok, asset}
            end

          state when state in [:pending, :ready] and asset.performer_id == performer_id ->
            {:ok, asset}

          _ ->
            {:error, :invalid_upload}
        end
      else
        false -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def recrop(actor, org, performer_id, crop) when is_map(crop) do
    with {:ok, normalized} <- Processor.normalize_crop(crop),
         {:ok, preset} <- Presets.fetch(@preset) do
      Access.run(actor, org, :manage, fn _ ->
        with {:ok, _} <- lock_performer(org, performer_id),
             {:ok, active} <- active_asset(org, performer_id, value(crop, :asset_id)) do
          supersede_pending(org, performer_id)

          asset = %Asset{
            organization_id: org,
            performer_id: performer_id,
            actor_id: actor,
            preset: @preset,
            preset_version: preset.version,
            status: :pending,
            mime_type: active.mime_type,
            size: active.size,
            crop: normalized,
            source_key: active.source_key,
            source_etag: active.source_etag
          }

          with {:ok, asset} <- Repo.insert(asset),
               {:ok, _} <- enqueue(asset) do
            {:ok, asset}
          end
        end
      end)
    end
  end

  def recrop(_, _, _, _), do: {:error, :invalid_crop}

  def retry(actor, org, performer_id, id) do
    Access.run(actor, org, :manage, fn _ ->
      with {:ok, _} <- lock_performer(org, performer_id),
           {:ok, asset} <- lock_asset(org, id),
           true <- asset.performer_id == performer_id and asset.status == :failed,
           {:ok, asset} <- asset |> change(status: :pending, error: nil) |> Repo.update(),
           {:ok, _} <- enqueue(asset) do
        {:ok, asset}
      else
        false -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def status(actor, org, performer_id) when is_integer(performer_id) do
    Access.run(actor, org, :manage, fn _ ->
      with :ok <- optional_performer(org, performer_id) do
        assets =
          Repo.all(
            from(a in performer_assets(org, performer_id),
              where: a.status in [:ready, :pending, :failed]
            )
          )

        {:ok,
         %{
           active: Enum.find(assets, &(&1.status == :ready)),
           pending: Enum.find(assets, &(&1.status in [:pending, :failed]))
         }}
      end
    end)
  end

  def original_url(actor, org, performer_id, expected_asset_id \\ nil)
      when is_integer(performer_id) do
    Access.run(actor, org, :manage, fn _ ->
      with :ok <- optional_performer(org, performer_id),
           {:ok, active} <- active_asset(org, performer_id, expected_asset_id),
           do: Storage.get_url(active.source_key)
    end)
  end

  @doc "For trusted entry points that have already authorized the performer in this organization."
  def active_variant(org, performer_id, variant, expected_asset_id \\ nil)
      when is_integer(performer_id) and variant in [:admin, :client] do
    with {:ok, active} <- active_asset(org, performer_id, expected_asset_id),
         %{"key" => key, "bytes" => bytes} <- active.variants[Atom.to_string(variant)],
         {:ok, url} <- Storage.get_url(key) do
      {:ok, %{url: url, asset_id: active.id, bytes: bytes}}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc false
  def fetch_pending(org, id) do
    case Repo.get_by(Asset, id: id, organization_id: org) do
      %Asset{status: :pending} = asset -> {:ok, asset}
      _ -> {:error, :stale_asset}
    end
  end

  @doc false
  def process(%Asset{} = asset) do
    with {:ok, preset} <- Presets.fetch(asset.preset, asset.preset_version),
         {:ok, asset, source} <- read_source(asset),
         {:ok, processed} <- Processor.process(source, asset.mime_type, asset.crop, preset),
         {:ok, variants} <- upload_variants(asset, processed.variants, preset),
         {:ok, result} <- publish(asset, processed.crop, variants) do
      if result == :ready, do: notify(asset), else: discard_pending(asset)
      :ok
    end
  end

  @doc false
  def fail(%Asset{} = asset, reason) do
    {count, _} =
      Repo.update_all(
        from(a in Asset,
          where:
            a.id == ^asset.id and a.organization_id == ^asset.organization_id and
              a.status == :pending
        ),
        set: [
          status: :failed,
          error: if(is_atom(reason), do: Atom.to_string(reason), else: "processing_failed"),
          updated_at: DateTime.utc_now()
        ]
      )

    if count > 0, do: notify(asset)
    :ok
  end

  @doc false
  def discard_pending(%Asset{} = asset) do
    Repo.update_all(
      from(a in Asset,
        where:
          a.id == ^asset.id and a.organization_id == ^asset.organization_id and
            a.status == :pending
      ),
      set: [status: :superseded, updated_at: DateTime.utc_now()]
    )

    :ok
  end

  @doc false
  def invalidate_legacy(org, performer_id) do
    now = DateTime.utc_now()
    supersede_pending(org, performer_id)

    Repo.update_all(
      from(a in performer_assets(org, performer_id), where: a.status == :ready),
      set: [status: :retired, updated_at: now]
    )

    :ok
  end

  @doc false
  def queue_legacy(org, performer_id) do
    OrganizationStorage.run(org, fn ->
      with {:ok, person} <- lock_performer(org, performer_id),
           false <-
             Repo.exists?(
               from(a in performer_assets(org, performer_id),
                 where: a.status in [:ready, :pending, :failed]
               )
             ),
           {:ok, mime_type, bytes} <- legacy_bytes(person.photo_data),
           {:ok, preset} <- Presets.fetch(@preset) do
        id = Ecto.UUID.generate()

        asset = %Asset{
          id: id,
          organization_id: org,
          performer_id: performer_id,
          status: :pending,
          preset: @preset,
          preset_version: preset.version,
          mime_type: mime_type,
          size: byte_size(bytes),
          crop: %{"fit" => "center"},
          legacy_digest: digest(person.photo_data),
          source_key: source_key(org, id, mime_type)
        }

        with {:ok, asset} <- Repo.insert(asset),
             {:ok, _} <- enqueue(asset) do
          {:ok, asset}
        end
      else
        _ -> {:ok, :skipped}
      end
    end)
  end

  defp read_source(%Asset{legacy_digest: digest} = asset) when is_binary(digest) do
    with {:ok, data} <-
           OrganizationStorage.run(asset.organization_id, fn ->
             with {:ok, person} <-
                    lock_performer(asset.organization_id, asset.performer_id, false),
                  true <- digest(person.photo_data) == digest do
               {:ok, person.photo_data}
             else
               _ -> {:error, :stale_asset}
             end
           end),
         {:ok, _mime_type, bytes} <- legacy_bytes(data),
         :ok <- Storage.put(asset.source_key, bytes, asset.mime_type),
         {:ok, sealed} <- Storage.head(asset.source_key),
         :ok <- verify_source(asset, sealed) do
      {:ok, %{asset | source_etag: sealed.etag}, bytes}
    end
  end

  defp read_source(asset) do
    with {:ok, info} <- Storage.head(asset.source_key),
         :ok <- verify_source(asset, info),
         true <- info.etag == asset.source_etag,
         {:ok, bytes} <- Storage.get(asset.source_key),
         true <- byte_size(bytes) == asset.size do
      {:ok, asset, bytes}
    else
      false -> {:error, :upload_changed}
      error -> error
    end
  end

  defp upload_variants(asset, variants, preset) do
    root = Path.dirname(Path.dirname(asset.source_key))

    Enum.reduce_while(variants, {:ok, %{}}, fn {name, bytes}, {:ok, uploaded} ->
      format = preset.variants[name].format
      key = "#{root}/versions/#{asset.id}/#{name}.#{format}"

      case Storage.put(key, bytes, "image/#{format}") do
        :ok ->
          info = %{"key" => key, "bytes" => byte_size(bytes)}
          {:cont, {:ok, Map.put(uploaded, Atom.to_string(name), info)}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp publish(asset, crop, variants) do
    org = asset.organization_id
    performer_id = asset.performer_id

    OrganizationStorage.run(org, fn ->
      with {:ok, person} <- lock_performer(org, performer_id, false),
           {:ok, current} <- lock_asset(org, asset.id),
           true <- current.status == :pending do
        if asset.legacy_digest && digest(person.photo_data) != asset.legacy_digest do
          with {:ok, _} <- current |> change(status: :superseded) |> Repo.update(),
               do: {:ok, :stale}
        else
          publish_locked(asset, current, crop, variants)
        end
      else
        _ -> {:ok, :stale}
      end
    end)
  end

  defp publish_locked(asset, current, crop, variants) do
    org = asset.organization_id
    performer_id = asset.performer_id

    Repo.update_all(
      from(a in performer_assets(org, performer_id), where: a.status == :ready),
      set: [status: :retired, updated_at: DateTime.utc_now()]
    )

    with {:ok, _} <-
           current
           |> change(
             status: :ready,
             variants: variants,
             crop: crop,
             source_etag: asset.source_etag,
             error: nil
           )
           |> Repo.update() do
      Audit.with_source(:system, nil, fn ->
        {1, _} =
          Repo.update_all(
            from(p in Performer, where: p.organization_id == ^org and p.id == ^performer_id),
            set: [
              thumbnail_data: photo_path(asset, "admin"),
              photo_data: photo_path(asset, "client")
            ]
          )

        {:ok, :ready}
      end)
    end
  end

  defp photo_path(asset, variant) do
    "/panel/companies/#{asset.organization_id}/staff/#{asset.performer_id}/photos/#{asset.id}/#{variant}"
  end

  defp notify(asset) do
    message = {:staff_photo_changed, asset.performer_id}

    for topic <- [
          "staff-photo:#{asset.organization_id}:#{asset.performer_id}",
          "staff-photo:#{asset.organization_id}"
        ] do
      Phoenix.PubSub.broadcast(Ritmica.PubSub, topic, message)
    end
  end

  defp supersede_pending(org, performer_id) do
    Repo.update_all(
      from(a in performer_assets(org, performer_id), where: a.status in [:pending, :failed]),
      set: [status: :superseded, updated_at: DateTime.utc_now()]
    )
  end

  defp enqueue(asset), do: Oban.insert(Worker.new(%{org: asset.organization_id, id: asset.id}))

  defp performer_assets(org, performer_id) do
    from(a in Asset,
      prefix: "public",
      where:
        a.organization_id == ^org and a.performer_id == ^performer_id and a.preset == ^@preset
    )
  end

  defp active_asset(org, performer_id, expected_id) do
    query = from(a in performer_assets(org, performer_id), where: a.status == :ready)

    case Repo.one(query) do
      %Asset{id: id} = asset when is_nil(expected_id) or expected_id == id -> {:ok, asset}
      %Asset{} -> {:error, :stale_editor}
      nil -> {:error, :not_found}
    end
  end

  defp locked_upload(actor, org, id) do
    with {:ok, asset} <- lock_asset(org, id),
         true <- asset.actor_id == actor do
      {:ok, asset}
    else
      _ -> {:error, :not_found}
    end
  end

  defp lock_asset(org, id) do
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

  defp optional_performer(_, nil), do: :ok

  defp optional_performer(org, performer_id) do
    with {:ok, _} <- lock_performer(org, performer_id), do: :ok
  end

  defp lock_performer(org, performer_id, active_only \\ true)

  defp lock_performer(org, performer_id, active_only) when is_integer(performer_id) do
    query =
      from(p in Performer,
        where: p.organization_id == ^org and p.id == ^performer_id,
        select_merge: %{photo_data: p.photo_data},
        lock: "FOR NO KEY UPDATE"
      )

    query = if active_only, do: where(query, [p], is_nil(p.dismissed_at)), else: query
    Access.found(Repo.one(query))
  end

  defp lock_performer(_, _, _), do: {:error, :not_found}

  defp validate_source(attrs, preset) do
    mime_type = value(attrs, :mime_type)
    size = value(attrs, :size)

    cond do
      mime_type not in preset.formats -> {:error, :unsupported_format}
      not is_integer(size) or size <= 0 -> {:error, :invalid_upload}
      size > preset.max_bytes -> {:error, :too_large}
      true -> {:ok, mime_type, size}
    end
  end

  defp verify_source(asset, %{size: size, mime_type: mime_type}) do
    if size == asset.size and mime_type == asset.mime_type,
      do: :ok,
      else: {:error, :upload_changed}
  end

  defp source_key(org, id, mime_type) do
    extension = %{"image/jpeg" => "jpg", "image/png" => "png", "image/webp" => "webp"}[mime_type]
    "companies/#{org}/photos/#{id}/original/source.#{extension}"
  end

  defp digest(data) when is_binary(data), do: :crypto.hash(:sha256, data)
  defp digest(_), do: nil

  defp legacy_bytes("data:" <> data) do
    with [mime_type, encoded] <- String.split(data, ";base64,", parts: 2),
         true <- mime_type in ~w(image/jpeg image/png image/webp),
         {:ok, bytes} <- Base.decode64(encoded),
         true <- byte_size(bytes) in 1..10_000_000 do
      {:ok, mime_type, bytes}
    else
      _ -> {:error, :invalid_image}
    end
  end

  defp legacy_bytes(_), do: {:error, :invalid_image}

  defp value(map, key), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))

  def client_photo(org, id) do
    case active_variant(org, id, :client) do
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
  end
end

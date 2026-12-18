defmodule Ritmica.Media.Processing do
  @moduledoc "Process a pending photo and publish only while the locked asset is still current."
  import Ecto.Changeset
  import Ecto.Query
  import Ritmica.Media.AssetAccess
  alias Ritmica.{Audit, OrganizationStorage, Repo}
  alias Ritmica.Catalog.Performer
  alias Ritmica.Media.{Asset, Presets, Processor, Storage}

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
end

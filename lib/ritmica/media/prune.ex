defmodule Ritmica.Media.Prune do
  @moduledoc false

  use Oban.Worker, queue: :media, max_attempts: 3
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.Repo
  alias Ritmica.Media.{Asset, Presets, Storage}

  @batch 100
  @day 86_400

  @impl true
  def perform(_job) do
    if Storage.configured?() do
      now = DateTime.utc_now()
      upload_cutoff = DateTime.add(now, -@day)
      retired_cutoff = DateTime.add(now, -7 * @day)

      with :ok <- prune_expired(upload_cutoff, retired_cutoff),
           :ok <- prune_staging(upload_cutoff),
           do: :ok
    else
      :ok
    end
  end

  defp prune_expired(upload_cutoff, retired_cutoff) do
    query =
      from(a in Asset,
        where:
          (a.status in [:uploading, :uploaded] and a.updated_at < ^upload_cutoff) or
            (a.status in [:retired, :superseded] and a.updated_at < ^retired_cutoff),
        order_by: [a.updated_at, a.id],
        limit: @batch,
        select: a.id
      )

    ids = Repo.all(query)

    with :ok <- prune_all(ids, &remove_expired(&1, upload_cutoff, retired_cutoff)) do
      if length(ids) == @batch, do: Oban.insert!(new(%{}))
      :ok
    end
  end

  defp remove_expired(id, upload_cutoff, retired_cutoff) do
    deadline = Storage.deadline()

    Repo.transact(fn ->
      case lock(id) do
        nil ->
          {:ok, :skipped}

        asset ->
          cond do
            asset.status in [:uploading, :uploaded] and
                DateTime.before?(asset.updated_at, upload_cutoff) ->
              remove_asset(asset, deadline)

            asset.status in [:retired, :superseded] and
                DateTime.before?(asset.updated_at, retired_cutoff) ->
              remove_asset(asset, deadline)

            true ->
              {:ok, :skipped}
          end
      end
    end)
  end

  defp remove_asset(asset, deadline) do
    with :ok <- delete_staging(asset, deadline),
         :ok <- delete_variants(asset, deadline),
         :ok <- delete_unreferenced_source(asset, deadline),
         {:ok, _} <- Repo.delete(asset) do
      {:ok, :removed}
    end
  end

  defp delete_unreferenced_source(asset, deadline) do
    # Multiple expired versions can share an original. Serialize this last
    # reference check even when separate cleanup jobs lock different rows.
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [asset.source_key])

    referenced? =
      Repo.exists?(
        from(a in Asset,
          where: a.source_key == ^asset.source_key and a.id != ^asset.id
        )
      )

    if referenced?, do: :ok, else: Storage.delete(asset.source_key, deadline)
  end

  defp delete_variants(asset, deadline) do
    with {:ok, preset} <- Presets.fetch(asset.preset, asset.preset_version) do
      root = Path.dirname(Path.dirname(asset.source_key))

      Enum.reduce_while(preset.variants, :ok, fn {name, spec}, :ok ->
        key = "#{root}/versions/#{asset.id}/#{name}.#{spec.format}"

        case Storage.delete(key, deadline) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    end
  end

  # Keep staging keys until all outstanding presigned PUT URLs have expired.
  # The source can then be removed, even if a browser replayed its signed PUT.
  defp prune_staging(cutoff) do
    ids =
      Repo.all(
        from(a in Asset,
          where: not is_nil(a.staging_key) and a.inserted_at < ^cutoff,
          order_by: [a.inserted_at, a.id],
          limit: @batch,
          select: a.id
        )
      )

    with :ok <- prune_all(ids, &remove_staging(&1, cutoff)) do
      if length(ids) == @batch, do: Oban.insert!(new(%{}))
      :ok
    end
  end

  defp remove_staging(id, cutoff) do
    deadline = Storage.deadline()

    Repo.transact(fn ->
      with %Asset{staging_key: key} = asset when is_binary(key) <- lock(id),
           true <- DateTime.before?(asset.inserted_at, cutoff),
           :ok <- delete_staging(asset, deadline) do
        asset |> change(staging_key: nil) |> Repo.update()
      else
        {:error, _} = error -> error
        _ -> {:ok, :skipped}
      end
    end)
  end

  defp delete_staging(%Asset{staging_key: nil}, _deadline), do: :ok
  defp delete_staging(%Asset{staging_key: key}, deadline), do: Storage.delete(key, deadline)

  defp lock(id), do: Repo.one(from(a in Asset, where: a.id == ^id, lock: "FOR UPDATE"))

  defp prune_all(ids, callback) do
    Enum.reduce_while(ids, :ok, fn id, :ok ->
      case callback.(id) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end
end

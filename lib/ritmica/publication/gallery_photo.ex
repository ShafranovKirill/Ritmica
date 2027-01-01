defmodule Ritmica.Publication.GalleryPhoto do
  @moduledoc false

  alias Ritmica.{Catalog, Repo}
  alias Ritmica.Publication.{Media, PublicCache}

  @sizes %{"320" => {320, "thumb"}, "720" => {720, "data"}, "1920" => {1920, "large"}}

  # Scope and revision are resolved inside the publication transaction. Encoding
  # legacy assets happens after it closes and never holds a database connection.
  def source(org, catalog, params, profile_allowed? \\ false) do
    with {size, column} <- Map.get(@sizes, params["size"]),
         {:ok, branch} <- id(params["branch_id"]),
         [_ | _] = offers <- Enum.filter(catalog.offerings, &(&1.branch.id == branch)),
         {:ok, reference} <- reference(offers, params, profile_allowed?) do
      case reference do
        {:service, ^branch, id, _} ->
          Ritmica.Publication.Relations.rows(
            [%{id: id}],
            :gallery_services,
            {:location, branch},
            :service
          )

        {:work, ^branch, id, _} ->
          Ritmica.Publication.Relations.rows(
            [%{id: id}],
            :gallery_staff,
            {:location, branch},
            :performer
          )

        _ ->
          :ok
      end

      load(org, reference, size, column)
    else
      _ -> {:error, :not_found}
    end
  end

  defp load(org, {:avatar, _} = reference, size, column) do
    with {nil, nil, nil, data} when is_binary(data) <-
           Catalog.public_gallery_asset(org, reference, column) do
      key =
        {:gallery_photo, org, Repo.organization_prefix(), reference, size,
         :crypto.hash(:sha256, data)}

      PublicCache.gallery_photo(key) || {:ok, {:source, key, size, nil, nil, nil, data}}
    else
      _ -> {:error, :not_found}
    end
  end

  defp load(org, reference, size, column) do
    revision = Catalog.public_revision(org)
    key = {:gallery_photo, org, Repo.organization_prefix(), revision, reference, size}

    case PublicCache.gallery_photo(key) do
      {:ok, _} = cached ->
        cached

      nil ->
        case Catalog.public_gallery_asset(org, reference, column) do
          {ready, original, crop, data} when is_binary(ready) or is_binary(data) ->
            {:ok, {:source, key, size, ready, original, crop, data}}

          _ ->
            {:error, :not_found}
        end
    end
  end

  def finish({:ok, {:source, key, size, ready, original, crop, data}}) do
    PublicCache.gallery_photo(key, fn ->
      with false <- is_binary(ready),
           :error <- recrop(original, crop, size) do
        legacy(data, nil, size)
      else
        true -> webp(ready)
        {:ok, _} = rendered -> rendered
      end
    end)
    |> case do
      {:ok, _} = result -> result
      _ -> {:error, :not_found}
    end
  end

  def finish(result), do: result

  defp recrop(original, crop, size) when is_map(crop), do: legacy(original, crop, size)
  defp recrop(_, _, _), do: :error

  defp legacy(data, crop, size) do
    with {:ok, bytes} <- bytes(data),
         {:ok, rendition} <- Media.gallery_photo(bytes, crop, size) do
      {:ok, {:webp, rendition}}
    else
      _ -> :error
    end
  end

  defp webp(data) do
    with {:ok, <<"RIFF", _::32, "WEBP", _::binary>> = bytes} <- bytes(data),
         do: {:ok, {:webp, bytes}}
  end

  defp bytes("data:image/" <> data) do
    case String.split(data, ";base64,", parts: 2) do
      [type, bytes] when type in ~w(jpeg png webp) -> Base.decode64(bytes)
      _ -> :error
    end
  end

  defp bytes(_), do: :error

  defp reference([%{branch: branch} | _], %{"kind" => "avatar", "photo" => "main"}, _),
    do: {:ok, {:avatar, branch.id}}

  defp reference([%{branch: branch} | _], %{"kind" => "branch", "photo" => photo}, _) do
    if valid?(photo) and Enum.any?(branch[:media] || [], &(&1["id"] == photo)),
      do: {:ok, {:branch, branch.id, photo, is_binary(branch[:address])}}
  end

  defp reference(offers, %{"kind" => "service", "photo" => photo, "service_id" => raw}, _) do
    with true <- valid?(photo),
         {:ok, service} <- id(raw),
         %{branch: branch} <-
           Enum.find(
             offers,
             &(&1.service.id == service and
                 Enum.any?(&1.service.gallery, fn item -> item["id"] == photo end))
           ) do
      {:ok, {:service, branch.id, service, photo}}
    end
  end

  defp reference(offers, %{"kind" => "work", "photo" => photo, "performer_id" => raw}, true) do
    with true <- valid?(photo),
         {:ok, performer} <- id(raw),
         %{branch: branch} <-
           Enum.find(
             offers,
             &(&1.performer.id == performer and &1.service.service_type != "group")
           ) do
      {:ok, {:work, branch.id, performer, photo}}
    end
  end

  defp reference(_, _, _), do: :error

  defp valid?(photo), do: is_binary(photo) and byte_size(photo) in 1..96

  defp id(value) do
    with {:ok, id} when id in 1..9_223_372_036_854_775_807 <- Ecto.Type.cast(:id, value),
         do: {:ok, id}
  end
end

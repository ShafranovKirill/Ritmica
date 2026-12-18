defmodule Ritmica.Catalog.Gallery do
  @moduledoc "Ordered photos stored on the authorized branch or service."
  import Ecto.Changeset

  def prepare(changeset, field) do
    case fetch_change(changeset, field) do
      {:ok, photos} when is_list(photos) and length(photos) <= 12 ->
        prepare_changes(changeset, &process(&1, field, photos))

      {:ok, _} ->
        add_error(changeset, field, "accepts up to 12 photos")

      :error ->
        changeset
    end
  end

  defp process(changeset, field, photos) do
    existing = Map.new(Map.get(changeset.data, field) || [], &{&1["id"], &1})

    Enum.reduce_while(photos, {:ok, []}, fn photo, {:ok, acc} ->
      case resolve(photo, existing, field) do
        {:ok, saved} -> {:cont, {:ok, [saved | acc]}}
        _ -> {:halt, :invalid}
      end
    end)
    |> case do
      {:ok, saved} ->
        if Enum.uniq_by(saved, & &1["id"]) == saved,
          do: store(changeset, field, Enum.reverse(saved)),
          else: add_error(changeset, field, "duplicate photo")

      :invalid ->
        add_error(changeset, field, "invalid photo")
    end
  end

  defp store(changeset, :gallery, photos) do
    first = List.first(photos)
    changeset |> put_change(:gallery, photos) |> put_change(:photo_data, first && first["data"])
  end

  defp store(changeset, field, photos), do: put_change(changeset, field, photos)

  defp resolve(%{"id" => id} = photo, existing, field) do
    with {:ok, saved} <- Map.fetch(existing, id),
         {:ok, purpose} <- purpose(photo, field, saved["purpose"] || "gallery") do
      {:ok, Map.put(saved, "purpose", purpose)}
    end
  end

  defp resolve(%{"data" => data} = photo, _, field) do
    with {:ok, purpose} <- purpose(photo, field, "gallery"),
         true <- Ritmica.Catalog.Photo.valid_data_url?(data),
         [_, encoded] <- String.split(data, ";base64,", parts: 2),
         {:ok, bytes} <- Base.decode64(encoded),
         {:ok, processed} <- Ritmica.Media.ImageVariants.catalog_photo(bytes) do
      {:ok,
       %{
         "id" => Ecto.UUID.generate(),
         "type" => "image/webp",
         "purpose" => purpose,
         "data" => processed
       }}
    end
  end

  defp resolve(_, _, _), do: :error

  defp purpose(photo, field, default) do
    case Map.get(photo, "purpose", default) do
      "gallery" -> {:ok, "gallery"}
      "directions" when field == :media -> {:ok, "directions"}
      _ -> :error
    end
  end
end

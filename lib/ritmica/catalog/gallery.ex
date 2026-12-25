defmodule Ritmica.Catalog.Gallery do
  @moduledoc "Ordered photos stored on the authorized branch or service."
  import Ecto.Changeset

  def portfolio(cs, edits) do
    prepare_changes(force_change(cs, :works, cs.data.works || %{}), fn cs ->
      saved = cs.data.works || %{}

      Enum.reduce_while(edits, put_change(cs, :works, saved), fn {key, photos}, acc ->
        existing = saved[key] || []

        linked =
          if key == "location" and is_list(photos) do
            for %{"from" => author, "id" => id} when is_binary(author) and author != "location" <-
                  photos,
                item <- saved[author] || [],
                item["id"] == id,
                do: Map.put(item, "author", author)
          else
            []
          end

        case collection(existing ++ linked, photos) do
          {:ok, items} ->
            {:cont, put_change(acc, :works, Map.put(get_field(acc, :works) || %{}, key, items))}

          _ ->
            {:halt, add_error(acc, :works, "invalid photo")}
        end
      end)
    end)
  end

  defp collection(existing, photos) when is_list(photos) and length(photos) <= 12 do
    saved = Map.new(existing, &{&1["id"], &1})
    items = Enum.map(photos, &square(&1, saved))

    if Enum.all?(items) and Enum.uniq_by(items, & &1["id"]) == items,
      do: {:ok, items},
      else: :error
  end

  defp collection(_, _), do: :error

  # A staged reframe must still belong to this collection when the form is saved.
  defp square(%{prepared: item, previous: id}, saved) when is_binary(id) do
    if old = saved[id], do: Map.merge(item, Map.take(old, ["id", "author"]))
  end

  defp square(%{prepared: item}, _), do: item

  defp square(%{"id" => id} = edit, saved) do
    if item = saved[id] do
      if Map.has_key?(edit, "crop") or is_nil(item["thumb"]) do
        if updated =
             render_square(item["original"] || item["data"], edit["crop"] || item["crop"], id),
           do: Map.merge(updated, Map.take(item, ["author"]))
      else
        item
      end
    end
  end

  defp square(%{"data" => url} = edit, _) do
    render_square(url, edit["crop"], Ecto.UUID.generate())
  end

  defp square(_, _), do: nil

  def render_square("data:" <> payload = url, frame, id) when byte_size(payload) <= 13_333_400 do
    with [type, encoded] <- String.split(payload, ";base64,", parts: 2),
         {:ok, bytes} <- Base.decode64(encoded),
         true <- type == Ritmica.Catalog.Photo.mime(bytes),
         {:ok, variants, crop} <- Ritmica.Media.ImageVariants.framed(:square, bytes, frame) do
      %{
        "id" => id,
        "purpose" => "gallery",
        "type" => "image/webp",
        "original" => url,
        "crop" => crop,
        "data" => "data:image/webp;base64," <> Base.encode64(variants.medium),
        "large" => "data:image/webp;base64," <> Base.encode64(variants.large),
        "thumb" => "data:image/webp;base64," <> Base.encode64(variants.small)
      }
    else
      _ -> nil
    end
  end

  def render_square(_, _, _), do: nil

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

  defp process(cs, :gallery, photos) do
    sources = cs.data.gallery_sources || %{}

    existing =
      for item <- cs.data.gallery || [], do: Map.put(item, "original", sources[item["id"]])

    case collection(existing, photos) do
      {:ok, items} ->
        cs
        |> put_change(:gallery_sources, Map.new(items, &{&1["id"], &1["original"]}))
        |> store(:gallery, Enum.map(items, &Map.delete(&1, "original")))

      _ ->
        add_error(cs, :gallery, "invalid photo")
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

  defp resolve(%{prepared: %{}} = photo, existing, :media) do
    with %{} = item <- square(photo, existing),
         {:ok, purpose} <-
           purpose(%{"purpose" => photo[:purpose] || item["purpose"]}, :media, "gallery") do
      {:ok, Map.put(item, "purpose", purpose)}
    end
  end

  defp resolve(%{"id" => id} = photo, existing, field) do
    with {:ok, saved} <- Map.fetch(existing, id),
         {:ok, purpose} <- purpose(photo, field, saved["purpose"] || "gallery") do
      {:ok, saved |> Map.put("purpose", purpose) |> Map.delete("legacy_cover")}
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

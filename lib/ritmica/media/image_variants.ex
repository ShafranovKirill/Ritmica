defmodule Ritmica.Media.ImageVariants do
  @moduledoc "Bounded decoding and encoding of form, staff and catalog images."
  alias Ritmica.Media.ImageMagick
  @max_bytes 12 * 1024 * 1024
  @logo_max_bytes 4 * 1024 * 1024

  def max_bytes, do: @max_bytes
  def logo_max_bytes, do: @logo_max_bytes

  # Staff portraits use the same bounded decoder and private temporary directory as form media.
  def staff_thumbnail("data:image/" <> image) do
    with [_, encoded] <- String.split(image, ";base64,", parts: 2),
         true <- byte_size(encoded) <= 700_000,
         {:ok, bytes} <- Base.decode64(encoded),
         {:ok, thumbnail} <- process_image("staff", bytes) do
      {:ok, "data:image/webp;base64," <> Base.encode64(thumbnail)}
    else
      _ -> {:error, :invalid_image}
    end
  end

  def staff_thumbnail(_), do: {:error, :invalid_image}

  def catalog_photo(bytes) when is_binary(bytes) and byte_size(bytes) <= 5 * 1024 * 1024 do
    with {:ok, image} <- process_image("catalog", bytes),
         do: {:ok, "data:image/webp;base64," <> Base.encode64(image)}
  end

  def catalog_photo(_), do: {:error, :too_large}

  def process(kind, data) when is_binary(data) and byte_size(data) <= @max_bytes do
    if kind == "logo" and byte_size(data) > @logo_max_bytes do
      {:error, :too_large}
    else
      process_image(kind, data)
    end
  end

  def process(_, _), do: {:error, :too_large}

  defp process_image(kind, data) do
    with {:ok, format} <- ImageMagick.format(data),
         {:ok, directory} <- ImageMagick.temporary_directory() do
      try do
        source = Path.join(directory, "source")
        input = format <> ":" <> source

        with :ok <- File.write(source, data),
             :ok <- inspect_image(input, kind) do
          variants(input, directory, kind)
        end
      after
        File.rm_rf(directory)
      end
    end
  end

  defp variants(input, directory, "catalog"), do: encode(input, directory, 1280, 350 * 1024)

  defp variants(input, directory, "staff") do
    path = Path.join(directory, "portrait.webp")

    with {:ok, _} <-
           ImageMagick.run("convert", [
             input,
             "-auto-orient",
             "-strip",
             "-thumbnail",
             "96x96^",
             "-gravity",
             "center",
             "-extent",
             "96x96",
             "-quality",
             "78",
             "WEBP:" <> path
           ]) do
      File.read(path)
    end
  end

  defp variants(input, directory, "logo") do
    with {:ok, small} <- encode(input, directory, 480, 120 * 1024) do
      {:ok, %{small: small, medium: <<>>, large: <<>>, band: <<>>}}
    end
  end

  defp variants(input, directory, _) do
    with {:ok, small} <- encode(input, directory, 480, 120 * 1024),
         {:ok, medium} <- encode(input, directory, 960, 120 * 1024),
         {:ok, large} <- encode(input, directory, 1600, 350 * 1024),
         {:ok, band} <- encode(input, directory, 960, 100 * 1024) do
      {:ok, %{small: small, medium: medium, large: large, band: band}}
    end
  end

  defp inspect_image(input, kind) do
    with {:ok, {w, h}} <- ImageMagick.dimensions(input, 32_000_000) do
      cond do
        kind == "logo" and (w != h or w < 128) -> {:error, :logo_dimensions}
        kind in ["cover", "background"] and (w < 640 or h < 360) -> {:error, :too_small}
        true -> :ok
      end
    end
  end

  defp encode(input, directory, width, budget) do
    file = Path.join(directory, "variant.webp")

    Enum.reduce_while([78, 62, 46, 32, 20], {:error, :encoding_failed}, fn quality, _ ->
      args = [
        input,
        "-auto-orient",
        "-strip",
        "-resize",
        "#{width}x#{width}>",
        "-quality",
        to_string(quality),
        "WEBP:" <> file
      ]

      with {:ok, _} <- ImageMagick.run("convert", args),
           {:ok, %{size: size}} <- File.stat(file),
           true <- size <= budget do
        {:halt, File.read(file)}
      else
        false -> {:cont, {:error, :encoding_failed}}
        _ -> {:halt, {:error, :invalid_image}}
      end
    end)
  end
end

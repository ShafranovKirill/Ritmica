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

  # All coordinates refer to the oriented image. Only stripped variants leave the editor.
  def framed(kind, bytes, frame)
      when kind in [:square, :cover] and is_binary(bytes) and byte_size(bytes) <= 10_000_000 do
    ratio = if kind == :cover, do: 400 / 237, else: 1
    framed_image(bytes, frame, ratio, &variants(&1, &2, kind))
  end

  def framed(_, _, _), do: {:error, :invalid_image}

  def gallery_photo(bytes, frame, size)
      when is_binary(bytes) and byte_size(bytes) <= @max_bytes and size in [320, 720, 1920] do
    if is_map(frame) do
      case framed_image(bytes, frame, 1, &gallery_variant(&1, &2, size)) do
        {:ok, photo, _} -> {:ok, photo}
        error -> error
      end
    else
      process_image({:gallery, size}, bytes)
    end
  end

  def gallery_photo(_, _, _), do: {:error, :invalid_image}

  defp framed_image(bytes, frame, ratio, render) do
    with {:ok, format} <- ImageMagick.format(bytes),
         {:ok, dir} <- ImageMagick.temporary_directory() do
      try do
        source = Path.join(dir, "source")
        input = format <> ":" <> source
        cropped = "PNG:" <> Path.join(dir, "crop.png")

        with :ok <- File.write(source, bytes),
             {:ok, {w, h}} <- ImageMagick.dimensions(input, 32_000_000),
             {:ok, box, normalized} <- geometry(frame, w, h, ratio),
             {:ok, _} <-
               ImageMagick.run("convert", [
                 input,
                 "-auto-orient",
                 "-strip",
                 "-crop",
                 box,
                 "+repage",
                 cropped
               ]),
             {:ok, variants} <- render.(cropped, dir) do
          {:ok, variants, normalized}
        end
      after
        File.rm_rf(dir)
      end
    end
  end

  defp geometry(nil, w, h, r) do
    width = min(w, h * r)
    height = width / r

    geometry(
      %{
        "x" => (1 - width / w) / 2,
        "y" => (1 - height / h) / 2,
        "width" => width / w,
        "height" => height / h
      },
      w,
      h,
      r
    )
  end

  defp geometry(%{"x" => x, "y" => y, "width" => a, "height" => b}, w, h, r)
       when is_number(x) and is_number(y) and is_number(a) and is_number(b) and x >= 0 and y >= 0 and
              a > 0 and b > 0 and x + a <= 1.000001 and y + b <= 1.000001 do
    width = round(a * w)
    height = round(width / r)

    if width > 0 and height > 0 and height <= h and abs(a * w - b * h * r) < 0.01 do
      left = min(round(x * w), w - width)
      top = min(round(y * h), h - height)

      {:ok, "#{width}x#{height}+#{left}+#{top}",
       %{"x" => x, "y" => y, "width" => a, "height" => b}}
    else
      {:error, :invalid_crop}
    end
  end

  defp geometry(_, _, _, _), do: {:error, :invalid_crop}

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

  defp variants(input, directory, :square) do
    with {:ok, small} <- gallery_variant(input, directory, 320),
         {:ok, medium} <- gallery_variant(input, directory, 720),
         {:ok, large} <- gallery_variant(input, directory, 1920),
         do: {:ok, %{small: small, medium: medium, large: large}}
  end

  defp variants(input, directory, {:gallery, size}), do: gallery_variant(input, directory, size)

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

  defp variants(input, directory, kind) do
    with {:ok, small} <- encode(input, directory, 480, 120 * 1024),
         {:ok, medium} <- encode(input, directory, 960, 120 * 1024),
         {:ok, large} <-
           encode(input, directory, if(kind == :cover, do: 1900, else: 1600), 350 * 1024),
         {:ok, band} <- encode(input, directory, 960, 100 * 1024) do
      {:ok, %{small: small, medium: medium, large: large, band: band}}
    end
  end

  defp inspect_image(input, kind) do
    with {:ok, {w, h}} <- ImageMagick.dimensions(input, 32_000_000) do
      cond do
        kind == "logo" and max(w, h) < 128 -> {:error, :logo_dimensions}
        kind in ["cover", "background"] and (w < 640 or h < 360) -> {:error, :too_small}
        true -> :ok
      end
    end
  end

  defp gallery_variant(input, directory, 320), do: encode(input, directory, 320, 96 * 1024)
  defp gallery_variant(input, directory, 720), do: encode(input, directory, 720, 180 * 1024)
  defp gallery_variant(input, directory, 1920), do: encode(input, directory, 1920, 900 * 1024)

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

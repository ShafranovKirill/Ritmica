defmodule Ritmica.Media.Processor do
  @moduledoc "Decode, orient, crop and encode the variants declared by an image preset."

  alias Ritmica.Media.ImageMagick

  @decode_options [
    timeout: "35s",
    limits:
      ~w(-limit thread 1 -limit memory 256MiB -limit map 512MiB -limit disk 2GiB -limit width 32KP -limit height 32KP)
  ]

  def normalize_crop(crop) when is_map(crop) do
    values = for key <- [:x, :y, :width, :height], do: val(crop, key)
    rotation = val(crop, :rotation) || 0

    case values do
      [x, y, width, height]
      when is_number(x) and is_number(y) and is_number(width) and is_number(height) and
             is_integer(rotation) and rotation in [0, 90, 180, 270] and x >= 0 and y >= 0 and
             width > 0 and height > 0 and
             x + width <= 1.00001 and y + height <= 1.00001 ->
        {:ok, %{"x" => x, "y" => y, "width" => width, "height" => height, "rotation" => rotation}}

      _ ->
        {:error, :invalid_crop}
    end
  end

  def normalize_crop(_), do: {:error, :invalid_crop}

  def process(bytes, mime_type, crop, preset)
      when is_binary(bytes) and byte_size(bytes) <= preset.max_bytes do
    with {:ok, format} <- ImageMagick.format(bytes),
         true <- mime_type == mime_type(format),
         {:ok, directory} <- ImageMagick.temporary_directory() do
      try do
        process_in_directory(bytes, format, directory, crop, preset)
      after
        File.rm_rf(directory)
      end
    else
      false -> {:error, :invalid_image}
      error -> error
    end
  end

  def process(_, _, _, _), do: {:error, :too_large}

  defp process_in_directory(bytes, format, directory, crop, preset) do
    source = Path.join(directory, "source")
    input = format <> ":" <> source

    with :ok <- File.write(source, bytes),
         {:ok, {w, h}} <- ImageMagick.dimensions(input, preset.max_pixels, @decode_options),
         {:ok, crop, geometry} <- crop_geometry(crop, w, h, preset.aspect_ratio),
         {:ok, prepared} <- prepare(input, directory, geometry, crop["rotation"], preset) do
      Enum.reduce_while(preset.variants, {:ok, %{crop: crop, variants: %{}}}, fn {name, spec},
                                                                                 {:ok, acc} ->
        case encode(prepared, directory, spec) do
          {:ok, bytes} -> {:cont, {:ok, put_in(acc.variants[name], bytes)}}
          error -> {:halt, error}
        end
      end)
    end
  end

  # The default geometry covers the source. It is also used for existing
  # images, fitting the requested aspect ratio centrally.
  defp crop_geometry(crop, w, h, ratio)
       when crop == %{"fit" => "center"} or (is_nil(crop) and is_nil(ratio)) do
    {cw, ch} = fit_ratio(w, h, ratio)

    crop_geometry(
      %{
        "x" => (w - cw) / 2 / w,
        "y" => (h - ch) / 2 / h,
        "width" => cw / w,
        "height" => ch / h,
        "rotation" => 0
      },
      w,
      h,
      ratio
    )
  end

  defp crop_geometry(crop, width, height, ratio) do
    with {:ok, crop} <- normalize_crop(crop) do
      {w, h} = if crop["rotation"] in [90, 270], do: {height, width}, else: {width, height}
      x = min(round(crop["x"] * w), w - 1)
      y = min(round(crop["y"] * h), h - 1)
      cw = max(1, round(crop["width"] * w))
      ch = max(1, round(crop["height"] * h))

      # Validate the selected geometry before adjusting rounding at the image edge.
      if aspect_matches?(cw, ch, ratio) do
        {cw, ch} = fit_ratio(min(cw, w - x), min(ch, h - y), ratio)

        actual = %{
          "x" => x / w,
          "y" => y / h,
          "width" => cw / w,
          "height" => ch / h,
          "rotation" => crop["rotation"]
        }

        {:ok, actual, "#{cw}x#{ch}+#{x}+#{y}"}
      else
        {:error, :invalid_crop}
      end
    end
  end

  defp aspect_matches?(_, _, nil), do: true
  defp aspect_matches?(w, h, {rw, rh}), do: abs(w * rh - h * rw) <= 2 * max(rw, rh)

  defp fit_ratio(w, h, nil), do: {w, h}

  defp fit_ratio(w, h, {rw, rh}) do
    if w * rh > h * rw,
      do: {max(1, div(h * rw, rh)), h},
      else: {w, max(1, div(w * rh, rw))}
  end

  defp prepare(input, directory, geometry, rotation, preset) do
    file = Path.join(directory, "prepared.miff")
    max_width = preset.variants |> Map.values() |> Enum.map(& &1.width) |> Enum.max()
    max_height = preset.variants |> Map.values() |> Enum.map(& &1.height) |> Enum.max()

    with {:ok, _} <-
           ImageMagick.run(
             "convert",
             [
               input,
               "-auto-orient",
               "-rotate",
               Integer.to_string(rotation),
               "+repage",
               "-crop",
               geometry,
               "+repage",
               "-strip",
               "-resize",
               "#{max_width}x#{max_height}>",
               "MIFF:" <> file
             ],
             @decode_options
           ) do
      {:ok, "MIFF:" <> file}
    end
  end

  defp encode(input, directory, spec) do
    file = Path.join(directory, "variant.#{spec.format}")

    # High-entropy images may exceed the requested budget even at the lowest acceptable
    # quality. Reduce the size and retry while preserving the original crop.
    for scale <- [1.0, 0.8, 0.6, 0.4, 0.25], quality <- qualities(spec.quality) do
      {max(1, round(spec.width * scale)), max(1, round(spec.height * scale)), quality}
    end
    |> Enum.reduce_while({:error, :encoding_failed}, fn {w, h, quality}, _ ->
      with {:ok, _} <-
             ImageMagick.run("convert", [
               input,
               "-strip",
               "-resize",
               "#{w}x#{h}>",
               "-quality",
               Integer.to_string(quality),
               String.upcase(spec.format) <> ":" <> file
             ]),
           {:ok, %{size: size}} <- File.stat(file) do
        if size <= spec.max_bytes,
          do: {:halt, File.read(file)},
          else: {:cont, {:error, :encoding_failed}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp qualities(quality), do: [quality | Enum.filter([70, 55, 40, 25], &(&1 < quality))]
  defp mime_type("JPEG"), do: "image/jpeg"
  defp mime_type("PNG"), do: "image/png"
  defp mime_type("WEBP"), do: "image/webp"

  defp val(map, key), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))
end

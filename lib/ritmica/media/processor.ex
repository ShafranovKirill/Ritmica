defmodule Ritmica.Media.Processor do
  @moduledoc "Decode, orient, crop and encode the variants declared by an image preset."

  alias Ritmica.Media.ImageHeader
  alias Vix.Vips.Operation

  @loader_options ["fail-on": :VIPS_FAIL_ON_WARNING]
  @input_errors ~w(animated invalid_crop invalid_image too_many_pixels unsupported_format encoding_failed)a
  @angles %{90 => :VIPS_ANGLE_D90, 180 => :VIPS_ANGLE_D180, 270 => :VIPS_ANGLE_D270}

  @doc false
  def configure do
    :ok = Vix.Vips.block_untrusted_set(true)
    :ok = Vix.Vips.concurrency_set(1)
    :ok = Vix.Vips.cache_set_max(0)
    :ok = Vix.Vips.cache_set_max_mem(128 * 1024 * 1024)
    Vix.Vips.cache_set_max_files(0)
  end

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
    with {:ok, format, {w, h}} <- ImageHeader.validate(bytes, mime_type, preset.max_pixels),
         {:ok, {image, _}} <- load(bytes, format, crop),
         {^w, ^h, bands} when bands in 1..5 <- Image.shape(image),
         1 <- Image.pages(image),
         {:ok, image} <- Image.GainMap.remove(image),
         {:ok, {oriented, _}} <- Operation.autorot(image),
         {width, height, _} <- Image.shape(oriented),
         {:ok, crop, {x, y, cw, ch}} <- crop_geometry(crop, width, height, preset.aspect_ratio),
         {:ok, rotated} <- rotate(oriented, crop["rotation"]),
         {:ok, cropped} <- Image.crop(rotated, x, y, cw, ch),
         {:ok, cropped} <- Image.to_colorspace(cropped, :srgb),
         {:ok, prepared} <- prepare(cropped, preset),
         {:ok, variants} <- encode_variants(prepared, preset) do
      {:ok, %{crop: crop, variants: variants}}
    else
      {:error, reason} when reason in @input_errors -> {:error, reason}
      _ -> {:error, :invalid_image}
    end
  end

  def process(_, _, _, _), do: {:error, :too_large}

  # Invoke only the decoder selected by the validated header.
  # The JPEG/PNG loaders keep their built-in denial-of-service limits enabled.
  defp load(bytes, format, crop) do
    access =
      if is_map(crop) and val(crop, :rotation) in [90, 180, 270],
        do: :VIPS_ACCESS_RANDOM,
        else: :VIPS_ACCESS_SEQUENTIAL

    with {:ok, {image, _} = loaded} <- load_buffer(bytes, format, access) do
      # Flips and rotations can require earlier source rows after later rows.
      # At this point only the header has been read, so reopen those images
      # with random access before the lazy decode pipeline is evaluated.
      if access == :VIPS_ACCESS_SEQUENTIAL and nontrivial_orientation?(image),
        do: load_buffer(bytes, format, :VIPS_ACCESS_RANDOM),
        else: {:ok, loaded}
    end
  end

  defp nontrivial_orientation?(image) do
    case Vix.Vips.Image.header_value(image, "orientation") do
      {:ok, orientation} -> orientation in 2..8
      _ -> false
    end
  end

  defp load_buffer(bytes, "JPEG", access),
    do: Operation.jpegload_buffer(bytes, @loader_options ++ [access: access, unlimited: false])

  defp load_buffer(bytes, "PNG", access),
    do: Operation.pngload_buffer(bytes, @loader_options ++ [access: access, unlimited: false])

  defp load_buffer(bytes, "WEBP", access),
    do: Operation.webpload_buffer(bytes, @loader_options ++ [access: access, n: 1])

  defp rotate(image, 0), do: {:ok, image}
  defp rotate(image, angle), do: Operation.rot(image, Map.fetch!(@angles, angle))

  defp encode_variants(prepared, preset) do
    Enum.reduce_while(preset.variants, {:ok, %{}}, fn {name, spec}, {:ok, variants} ->
      case encode(prepared, spec) do
        {:ok, bytes} -> {:cont, {:ok, Map.put(variants, name, bytes)}}
        error -> {:halt, error}
      end
    end)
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

        {:ok, actual, {x, y, cw, ch}}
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

  defp prepare(image, preset) do
    max_width = preset.variants |> Map.values() |> Enum.map(& &1.width) |> Enum.max()
    max_height = preset.variants |> Map.values() |> Enum.map(& &1.height) |> Enum.max()

    # Materialize only the bounded largest derivative, so the lazy decoder
    # streams the original once and all smaller variants can reuse it.
    with {:ok, resized} <- fit(image, max_width, max_height),
         do: Image.copy_memory(resized)
  end

  defp fit(image, max_width, max_height) do
    {w, h, _} = Image.shape(image)
    scale = min(1.0, min(max_width / w, max_height / h))
    if scale == 1.0, do: {:ok, image}, else: Image.resize(image, scale)
  end

  defp encode(input, spec) do
    for scale <- [1.0, 0.8, 0.6, 0.4, 0.25], quality <- qualities(spec.quality) do
      {max(1, round(spec.width * scale)), max(1, round(spec.height * scale)), quality}
    end
    |> Enum.reduce_while({:error, :encoding_failed}, fn {w, h, quality}, _ ->
      with {:ok, resized} <- fit(input, w, h),
           {:ok, bytes} <-
             Image.write(resized, :memory,
               suffix: "." <> spec.format,
               quality: quality,
               strip_metadata: true
             ) do
        if byte_size(bytes) <= spec.max_bytes,
          do: {:halt, {:ok, bytes}},
          else: {:cont, {:error, :encoding_failed}}
      else
        _ -> {:halt, {:error, :encoding_failed}}
      end
    end)
  end

  defp qualities(quality), do: [quality | Enum.filter([70, 55, 40, 25], &(&1 < quality))]
  defp val(map, key), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))
end

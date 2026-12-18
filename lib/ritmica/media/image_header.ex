defmodule Ritmica.Media.ImageHeader do
  @moduledoc false

  import Bitwise

  alias Ritmica.Media.ImageMagick

  @max_dimension 32_000
  @mime_types %{"JPEG" => "image/jpeg", "PNG" => "image/png", "WEBP" => "image/webp"}
  @jpeg_sof [0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF]

  @doc "Check the actual format and declared pixel dimensions before invoking a native decoder."
  def validate(bytes, mime_type, max_pixels) do
    with {:ok, format} <- ImageMagick.format(bytes),
         true <- @mime_types[format] == mime_type,
         {:ok, {w, h}} <- dimensions(format, bytes),
         true <- w > 0 and h > 0 do
      if w <= @max_dimension and h <= @max_dimension and w * h <= max_pixels,
        do: {:ok, format, {w, h}},
        else: {:error, :too_many_pixels}
    else
      false -> {:error, :invalid_image}
      error -> error
    end
  end

  defp dimensions("JPEG", <<0xFF, 0xD8, data::binary>>), do: jpeg_segments(data)

  defp dimensions(
         "PNG",
         <<137, "PNG", 13, 10, 26, 10, 13::32, "IHDR", w::32, h::32, _::binary>>
       ),
       do: {:ok, {w, h}}

  defp dimensions("WEBP", <<"RIFF", length::little-32, "WEBP", chunks::binary>>)
       when length == byte_size(chunks) + 4,
       do: webp_chunks(chunks, nil)

  defp dimensions(_, _), do: {:error, :invalid_image}

  defp jpeg_segments(<<0xFF, data::binary>>), do: jpeg_marker(data)
  defp jpeg_segments(_), do: {:error, :invalid_image}

  # Consume marker fill bytes as sub-binaries, without copying the remainder.
  defp jpeg_marker(<<0xFF, rest::binary>>), do: jpeg_marker(rest)
  defp jpeg_marker(<<0x01, rest::binary>>), do: jpeg_segments(rest)

  defp jpeg_marker(<<marker, length::16, data::binary>>)
       when length >= 2 and
              marker not in [
                0x00,
                0xD8,
                0xD9,
                0xDA,
                0xD0,
                0xD1,
                0xD2,
                0xD3,
                0xD4,
                0xD5,
                0xD6,
                0xD7
              ] do
    size = length - 2

    case data do
      <<payload::binary-size(size), _::binary>> when marker in @jpeg_sof ->
        jpeg_frame(payload)

      <<_::binary-size(size), rest::binary>> ->
        jpeg_segments(rest)

      _ ->
        {:error, :invalid_image}
    end
  end

  defp jpeg_marker(_), do: {:error, :invalid_image}

  defp jpeg_frame(<<precision, h::16, w::16, channels, descriptors::binary>>)
       when precision in [8, 12] and channels in 1..4 and byte_size(descriptors) == channels * 3,
       do: {:ok, {w, h}}

  defp jpeg_frame(_), do: {:error, :invalid_image}

  defp webp_chunks(<<>>, {w, h}), do: {:ok, {w, h}}

  defp webp_chunks(<<chunk::binary-size(4), length::little-32, data::binary>>, dimensions) do
    padding = rem(length, 2)

    case data do
      <<payload::binary-size(length), _::binary-size(padding), rest::binary>> ->
        with {:ok, dimensions} <- webp_chunk(chunk, payload, dimensions),
             do: webp_chunks(rest, dimensions)

      _ ->
        {:error, :invalid_image}
    end
  end

  defp webp_chunks(_, _), do: {:error, :invalid_image}

  defp webp_chunk(chunk, _, _) when chunk in ["ANIM", "ANMF"], do: {:error, :animated}

  defp webp_chunk("VP8X", <<flags, _::24, w::little-24, h::little-24>>, dimensions) do
    if band(flags, 2) != 0,
      do: {:error, :animated},
      else: webp_size(dimensions, {w + 1, h + 1})
  end

  defp webp_chunk(
         "VP8 ",
         <<_::24, 0x9D, 0x01, 0x2A, w::little-16, h::little-16, _::binary>>,
         dimensions
       ),
       do: webp_size(dimensions, {band(w, 0x3FFF), band(h, 0x3FFF)})

  defp webp_chunk("VP8L", <<0x2F, bits::little-32, _::binary>>, dimensions) do
    if bits >>> 29 == 0 do
      w = band(bits, 0x3FFF) + 1
      h = band(bits >>> 14, 0x3FFF) + 1
      webp_size(dimensions, {w, h})
    else
      {:error, :invalid_image}
    end
  end

  defp webp_chunk(chunk, _, _) when chunk in ["VP8X", "VP8 ", "VP8L"],
    do: {:error, :invalid_image}

  defp webp_chunk(_, _, dimensions), do: {:ok, dimensions}

  defp webp_size(nil, dimensions), do: {:ok, dimensions}
  defp webp_size(dimensions, dimensions), do: {:ok, dimensions}
  defp webp_size(_, _), do: {:error, :invalid_image}
end

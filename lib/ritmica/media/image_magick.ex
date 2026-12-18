defmodule Ritmica.Media.ImageMagick do
  @moduledoc false

  @limits ~w(-limit thread 1 -limit memory 256MiB -limit map 256MiB -limit disk 512MiB -limit width 32KP -limit height 32KP)

  def format(<<255, 216, 255, _::binary>>), do: {:ok, "JPEG"}

  def format(<<137, "PNG", 13, 10, 26, 10, chunks::binary>>),
    do: png_format(chunks)

  def format(<<"RIFF", _::32, "WEBPVP8X", 10::little-32, flags, _::binary>>)
      when Bitwise.band(flags, 2) != 0, do: {:error, :animated}

  def format(<<"RIFF", _::32, "WEBP", _::binary>>), do: {:ok, "WEBP"}
  def format(_), do: {:error, :unsupported_format}

  defp png_format(<<_::32, "acTL", _::binary>>), do: {:error, :animated}
  defp png_format(<<_::32, "IEND", _::binary>>), do: {:ok, "PNG"}

  defp png_format(<<size::32, _::32, _::binary-size(size), _::32, rest::binary>>),
    do: png_format(rest)

  defp png_format(_), do: {:error, :invalid_image}

  def temporary_directory do
    directory = Path.join(System.tmp_dir!(), "ritmica-media-" <> Ecto.UUID.generate())
    with :ok <- File.mkdir(directory), :ok <- File.chmod(directory, 0o700), do: {:ok, directory}
  end

  def dimensions(input, max_pixels, opts \\ []) do
    with {:ok, dimensions} <-
           run(
             "identify",
             ["-ping", "-format", "%w %h %n orientation:%[orientation]", input],
             opts
           ),
         [width, height, "1", orientation] <- String.split(dimensions),
         {w, ""} <- Integer.parse(width),
         {h, ""} <- Integer.parse(height),
         true <- w > 0 and h > 0 do
      if w * h > max_pixels do
        {:error, :too_many_pixels}
      else
        if orientation in ~w(orientation:LeftTop orientation:RightTop orientation:RightBottom orientation:LeftBottom),
          do: {:ok, {h, w}},
          else: {:ok, {w, h}}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_image}
    end
  end

  def run(command, args, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, "12s")
    limits = Keyword.get(opts, :limits, @limits)

    case System.cmd(
           "timeout",
           [
             "-k",
             "2s",
             timeout,
             command | limits ++ ["-regard-warnings", "-limit", "list-length", "2"] ++ args
           ],
           stderr_to_stdout: true
         ) do
      {output, 0} -> {:ok, output}
      {_, status} when status in [124, 137] -> {:error, :processor_timeout}
      _ -> {:error, :invalid_image}
    end
  rescue
    ErlangError -> {:error, :processor_unavailable}
  end
end

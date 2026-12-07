defmodule RitmicaWeb.StaffPhotoUpload do
  @moduledoc false
  def read(path) do
    with {:ok, bytes} <- File.read(path),
         true <- byte_size(bytes) <= 512_000,
         mime when not is_nil(mime) <- image_mime(bytes) do
      "data:#{mime};base64,#{Base.encode64(bytes)}"
    else
      _ -> :invalid
    end
  end

  defp image_mime(<<137, 80, 78, 71, 13, 10, 26, 10, _::binary>>), do: "image/png"
  defp image_mime(<<255, 216, 255, _::binary>>), do: "image/jpeg"
  defp image_mime(<<"RIFF", _::binary-size(4), "WEBP", _::binary>>), do: "image/webp"
  defp image_mime(_), do: nil
end

defmodule RitmicaWeb.StaffPhotoUpload do
  @moduledoc false
  alias Ritmica.Catalog.Photo

  def read(path) do
    with {:ok, bytes} <- File.read(path),
         true <- byte_size(bytes) <= 512_000,
         mime when not is_nil(mime) <- Photo.mime(bytes) do
      "data:#{mime};base64,#{Base.encode64(bytes)}"
    else
      _ -> :invalid
    end
  end
end

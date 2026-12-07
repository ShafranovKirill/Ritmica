defmodule Ritmica.Catalog.Photo do
  @moduledoc false

  def valid_data_url?("data:" <> data) when byte_size(data) <= 700_000 do
    with [expected, encoded] when expected in ["image/png", "image/jpeg", "image/webp"] <-
           String.split(data, ";base64,", parts: 2),
         {:ok, bytes} <- Base.decode64(encoded) do
      byte_size(bytes) <= 512_000 and mime(bytes) == expected
    else
      _ -> false
    end
  end

  def valid_data_url?(_), do: false

  def mime(<<137, 80, 78, 71, 13, 10, 26, 10, _::binary>>), do: "image/png"
  def mime(<<255, 216, 255, _::binary>>), do: "image/jpeg"
  def mime(<<"RIFF", _::binary-size(4), "WEBP", _::binary>>), do: "image/webp"
  def mime(_), do: nil
end

defmodule Ritmica.Catalog.Photo do
  @moduledoc false
  defdelegate valid_data_url?(data), to: Ritmica.ImageData
  defdelegate mime(bytes), to: Ritmica.ImageData
end

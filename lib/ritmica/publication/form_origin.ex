defmodule Ritmica.Publication.FormOrigin do
  @moduledoc false
  defdelegate normalize_origin(value), to: Ritmica.URLOrigin
  defdelegate origin_of(url), to: Ritmica.URLOrigin
  defdelegate safe_url?(url), to: Ritmica.URLOrigin
end

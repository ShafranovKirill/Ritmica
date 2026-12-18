defmodule Ritmica.Publication.Runtime do
  @moduledoc "Ordered publication processes supervised by the application."
  def children, do: [Ritmica.Publication.PublicCache, Ritmica.Publication.EditorPreview]
end

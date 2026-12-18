defmodule Ritmica.Publication.Appearance do
  @moduledoc "Upload limits, initial crops and presentation settings without access to media storage."
  alias Ritmica.Media.ImageVariants
  @frame %{"x" => 50, "y" => 50, "zoom" => 100}
  defdelegate max_bytes(), to: ImageVariants

  defdelegate logo_max_bytes(), to: ImageVariants

  def frames(id, "logo"), do: %{"id" => id}
  def frames(id, "cover"), do: Map.merge(frames(id), %{"fit" => "contain", "shade" => 0})
  def frames(id, "background"), do: frames(id)

  def frames(id), do: %{"id" => id, "wide" => @frame, "narrow" => @frame, "shade" => 25}

  def settings(theme, kind), do: get_in(theme, ["media", kind])

  def valid_frame?(%{"x" => x, "y" => y, "zoom" => zoom}),
    do:
      is_integer(x) and x in 0..100 and is_integer(y) and y in 0..100 and is_integer(zoom) and
        zoom in 100..300

  def valid_frame?(_), do: false
end

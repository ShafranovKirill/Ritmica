defmodule Ritmica.PublicURL do
  @moduledoc "Configured origin for public links and payment redirects."
  def base_url, do: Application.get_env(:ritmica, :public_base_url, "https://ritmica.local")
end

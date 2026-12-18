defmodule Ritmica.PublicURL do
  @moduledoc "Configured origin for public links and payment redirects."
  def base_url, do: Application.get_env(:ritmica, :public_base_url, "https://ritmica.local")
  def form_path(slug), do: "/public/" <> slug <> "/form"
  def form_path(slug, "form"), do: form_path(slug)
  def form_path(slug, form_slug), do: "/public/" <> slug <> "/f/" <> form_slug
end

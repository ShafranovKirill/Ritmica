defmodule Ritmica.PublicURL do
  @moduledoc "Configured origin for public links and payment redirects."
  # Only the local fixture loader supplies explicit bindings for historical demo pages.
  def demo_form_id(org, branch) do
    Application.get_env(:ritmica, :demo_location_forms, %{})[{org, branch}]
  end

  def local?, do: Application.get_env(:ritmica, :local_site_addresses, false)
  def base_url, do: Application.get_env(:ritmica, :public_base_url, "https://ritmica.local")
  def form_path(slug), do: "/public/" <> slug <> "/form"
  def form_path(slug, "form"), do: form_path(slug)
  def form_path(slug, form_slug), do: "/public/" <> slug <> "/f/" <> form_slug
end

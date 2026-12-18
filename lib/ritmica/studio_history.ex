defmodule Ritmica.StudioHistory do
  @moduledoc "Supported studio versions compiled from the platform migrations."
  alias Ritmica.OrganizationVersions
  @directory Path.expand("../../priv/repo/migrations", __DIR__)
  @files OrganizationVersions.files(@directory)
  for file <- @files, do: @external_resource(file)
  @versions OrganizationVersions.history!(@files)

  def __mix_recompile__?, do: OrganizationVersions.files(@directory) != @files
  def versions, do: @versions
  def supported?(version), do: version in @versions
end

defmodule Ritmica.Media.Presets do
  @moduledoc "Versioned image processing presets used by uploaders and background workers."

  @employee_photo %{
    version: 1,
    aspect_ratio: {1, 1},
    formats: ~w(image/jpeg image/png image/webp),
    max_bytes: 10_000_000,
    max_pixels: 100_000_000,
    variants: %{
      client: %{width: 1200, height: 1200, format: "webp", quality: 85, max_bytes: 1_000_000},
      admin: %{width: 160, height: 160, format: "webp", quality: 80, max_bytes: 30_000}
    }
  }

  # Keep older definitions when adding a version so queued jobs and cleanup
  # can still resolve the preset used when their original was uploaded.
  @presets %{"employee_photo" => %{1 => @employee_photo}}

  def fetch(name) when is_atom(name), do: fetch(Atom.to_string(name))

  def fetch(name) do
    case Map.fetch(@presets, name) do
      {:ok, versions} -> {:ok, Map.fetch!(versions, Enum.max(Map.keys(versions)))}
      :error -> {:error, :unknown_preset}
    end
  end

  def fetch(name, version) when is_atom(name), do: fetch(Atom.to_string(name), version)

  def fetch(name, version) do
    case get_in(@presets, [name, version]) do
      nil -> {:error, :unknown_preset}
      preset -> {:ok, preset}
    end
  end
end

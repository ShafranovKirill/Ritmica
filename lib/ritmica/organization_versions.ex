defmodule Ritmica.OrganizationVersions do
  @moduledoc "Builds the release's supported history from the ordered Ecto migration files."

  def files(directory), do: Path.wildcard(Path.join(directory, "[0-9]*_*.exs")) |> Enum.sort()

  def history!(files) do
    versions =
      for file <- files,
          [_, version] <-
            Regex.scan(~r/^\s*CREATE FUNCTION platform\.apply_studio_v(\d+)\(/m, File.read!(file)),
          do: String.to_integer(version)

    history = [1 | versions]

    if history != Enum.to_list(1..length(history)),
      do:
        raise(
          ArgumentError,
          "studio versions must be consecutive and unique: #{inspect(history)}"
        )

    history
  end
end

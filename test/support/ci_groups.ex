defmodule Ritmica.CIGroups do
  @moduledoc "Partition Mix's test files by their top-level test directory."

  @groups ~w(foundation workplace catalog scheduling shifts channels payments growth browser)

  def assign!(files) do
    if files == [], do: raise(ArgumentError, "No test files discovered")

    if length(files) != length(Enum.uniq(files)),
      do: raise(ArgumentError, "Duplicate test files")

    assigned =
      Enum.group_by(Enum.sort(files), fn file ->
        case Path.split(file) do
          ["test", group, _ | _] when group in @groups -> group
          _ -> raise ArgumentError, "Unassigned test file: #{file}"
        end
      end)

    case @groups -- Map.keys(assigned) do
      [] -> assigned
      missing -> raise ArgumentError, "Empty groups: #{Enum.join(missing, ", ")}"
    end
  end
end

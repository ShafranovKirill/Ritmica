Mix.start()
Mix.env(:test)

Code.require_file("../test/support/ci_groups.ex", __DIR__)

files =
  Mix.Project.in_project(:ritmica, ".", fn _ ->
    config = Mix.Project.config()

    Mix.Utils.extract_files(
      Keyword.fetch!(config, :test_paths),
      Keyword.fetch!(config, :test_pattern)
    )
  end)

assigned = Ritmica.CIGroups.assign!(files)

case System.argv() do
  ["matrix"] ->
    matrix =
      for {group, paths} <- Enum.sort(assigned), do: %{group: group, files: length(paths)}

    IO.puts(:json.encode(%{include: matrix}))

  ["files", group] ->
    case Map.fetch(assigned, group) do
      {:ok, group_files} -> Enum.each(group_files, &IO.puts/1)
      :error -> Mix.raise("Unknown or empty test group: #{group}")
    end

  _ ->
    Mix.raise("Usage: elixir scripts/test_groups.exs matrix | files GROUP")
end

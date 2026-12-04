Mix.start()
Mix.env(:test)

groups = [
  {"foundation", "test/foundation/"},
  {"catalog", "test/catalog/"},
  {"scheduling", "test/scheduling/"},
  {"channels", "test/channels/"},
  {"payments", "test/payments/"},
  {"growth", "test/growth/"}
]

files =
  Mix.Project.in_project(:ritmica, ".", fn _ ->
    config = Mix.Project.config()

    Mix.Utils.extract_files(
      Keyword.fetch!(config, :test_paths),
      Keyword.fetch!(config, :test_pattern)
    )
  end)

assigned =
  Enum.group_by(files, fn file ->
    case Enum.filter(groups, fn {_, directory} -> String.starts_with?(file, directory) end) do
      [{group, _}] -> group
      _ -> Mix.raise("Test must belong to exactly one CI group: #{file}")
    end
  end)

case System.argv() do
  ["matrix"] ->
    matrix =
      for {group, _} <- groups, Map.has_key?(assigned, group), do: %{group: group}

    IO.puts(:json.encode(%{include: matrix}))

  ["files", group] ->
    case Map.fetch(assigned, group) do
      {:ok, group_files} -> group_files |> Enum.sort() |> Enum.each(&IO.puts/1)
      :error -> Mix.raise("Unknown or empty test group: #{group}")
    end

  _ ->
    Mix.raise("Usage: elixir scripts/test_groups.exs matrix | files GROUP")
end

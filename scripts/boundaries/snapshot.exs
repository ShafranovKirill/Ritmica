defmodule BoundarySnapshot do
  @moduledoc "Sorted review input. A schema mapping does not imply exclusive table ownership."

  def rows(policy, registry, edges) do
    owners =
      for {owner, deps} <- policy.owners, dep <- [owner | deps] do
        if owner == dep, do: "owner #{owner}", else: "allows #{owner} #{dep}"
      end

    modules =
      Enum.flat_map(registry, fn [owner, name, table, exports] ->
        mappings = if table == "-", do: [], else: ["table #{table} #{owner} #{name}"]
        api = for op <- String.split(exports, ","), op != "-", do: "export #{name}.#{op}"
        ["module #{name} #{owner}" | mappings ++ api]
      end)

    calls =
      for {from, to, op} = edge <- edges do
        kind = if op in ["ref", "import"], do: op, else: "call"
        verdict = if BoundaryPolicy.allowed?(policy, edge), do: "allowed", else: "forbidden"
        "#{kind} #{from} -> #{to}.#{op} #{verdict}"
      end

    Enum.sort(owners ++ modules ++ calls)
  end

  def write(path, policy, edges) do
    registry = File.stream!("scripts/boundaries/modules.txt") |> Enum.map(&String.split/1)
    File.write!(path, Enum.map(rows(policy, registry, edges), &[&1, "\n"]))
  end
end

alias Relix.Relations.{Generator, Registry}

entries = Keyword.take(Mix.Project.config()[:relations], [:catalog, :spaces, :crm])
true = Enum.sort(Keyword.keys(entries)) == [:catalog, :crm, :spaces]
dirs = for {_, entry} <- entries, do: entry[:registry]

unique! = fn values ->
  if Enum.uniq(values) != values, do: raise("duplicate relation registration")
end

providers = Enum.flat_map(dirs, & &1.__relix__(:providers))
unique!.(Keyword.keys(providers))
unique!.(Keyword.values(providers))
unique!.(for d <- dirs, q <- d.__relix__(:questions), do: q.key)

for d <- dirs, {type, codec} <- d.__relix__(:types), reduce: %{} do
  types ->
    ^codec = Map.get(types, type, codec)
    Map.put(types, type, codec)
end

links =
  for {name, entry} <- entries, into: "" do
    dir = entry[:registry]
    Registry.check!(dir, entry[:modules].(), entry[:allowed])
    if System.argv() == ["--write"], do: Generator.write!(dir, entry)
    for {path, bytes} <- Generator.files(dir, entry), do: ^bytes = File.read!(path)
    "- [#{name}](#{name}.md) · [JSON](#{name}.json)\n"
  end

edges =
  for dir <- dirs, into: "", do: String.replace_prefix(Generator.graph(dir), "flowchart LR\n", "")

index = "# Связи Ritmica\n\n#{links}\n```mermaid\nflowchart LR\n#{edges}```\n"
path = "docs/modules/relations/README.md"
if System.argv() == ["--write"], do: File.write!(path, index)
^index = File.read!(path)

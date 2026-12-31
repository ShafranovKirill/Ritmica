alias Relix.Relations.{Generator, Manifest, Registry}

Code.require_file("relation_inventory.exs", __DIR__)
entries = RelationInventory.production!(Mix.Project.config()[:relations])
dirs = for {_, entry} <- entries, do: entry[:registry]

unique! = fn values ->
  if Enum.uniq(values) != values, do: raise("duplicate relation registration")
end

catalogs = for dir <- dirs, do: Manifest.decode!(Manifest.encode(dir))
unique!.(Enum.flat_map(catalogs, &Map.keys/1))

unique!.(
  Enum.flat_map(catalogs, fn catalog -> Enum.uniq(for {_, q} <- catalog, do: q["module"]) end)
)

codes =
  for catalog <- catalogs do
    for {key, _} <- catalog, uniq: true, do: hd(String.split(key, "."))
  end

unique!.(List.flatten(codes))

for catalog <- catalogs, {_, q} <- catalog, {type, codec} <- q["codecs"], reduce: %{} do
  types ->
    ^codec = Map.get(types, type, codec)
    Map.put(types, type, codec)
end

# Examine every production beam independently of the configured provider names.
registered = for catalog <- catalogs, {_, q} <- catalog, uniq: true, do: q["module"]
_ = Application.load(:ritmica)
{:ok, mods} = :application.get_key(:ritmica, :modules)

actual =
  for mod <- mods,
      Code.ensure_loaded?(mod),
      function_exported?(mod, :__info__, 1),
      source = to_string(mod.__info__(:compile)[:source]),
      String.starts_with?(source, Path.expand("lib") <> "/"),
      Relix.Relations.Provider in List.flatten(
        Keyword.get_values(mod.__info__(:attributes), :behaviour)
      ),
      do: Atom.to_string(mod)

true = Enum.sort(actual) == Enum.sort(registered)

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

Code.require_file("boundaries/policy.exs", __DIR__)
Code.require_file("boundaries/trace.exs", __DIR__)
policy = BoundaryPolicy.load()
{modules, edges} = BoundaryTrace.collect()
names = Enum.map(Map.keys(modules), &inspect/1)

if path = System.get_env("RITMICA_BOUNDARY_SNAPSHOT") do
  Code.require_file("boundaries/snapshot.exs", __DIR__)
  BoundarySnapshot.write(path, policy, edges)
end

case BoundaryPolicy.check(policy, names, edges) ++ BoundaryPolicy.contracts() do
  [] -> :ok
  errors -> Mix.raise(Enum.join(Enum.sort(errors), "\n"))
end

IO.puts(
  "Checked #{length(names)} modules, #{length(edges)} edges, #{MapSet.size(policy.exceptions)} exceptions"
)

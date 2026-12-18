defmodule BoundaryPolicy do
  def load do
    # Dependencies must point to an earlier owner. A new cycle cannot be approved
    # just by adding both directions to the list of dependencies.
    owners =
      Enum.reduce(rows("owners"), %{}, fn [owner | deps], acc ->
        if Map.has_key?(acc, owner) or Enum.any?(deps, &(not Map.has_key?(acc, &1))),
          do: raise("Duplicate owner, unknown dependency or cycle at #{owner}")

        Map.put(acc, owner, deps)
      end)

    modules =
      Enum.reduce(rows("modules"), %{}, fn [owner, name, _table, exports], acc ->
        if Map.has_key?(acc, name), do: raise("Duplicate module #{name}")
        Map.fetch!(owners, owner)
        Map.put(acc, name, {owner, String.split(exports, ",")})
      end)

    exceptions =
      Enum.map(rows("exceptions"), fn [from, to, op, stage, _reason] ->
        true = String.to_integer(stage) in 5..12
        {from, to, op}
      end)

    if length(exceptions) != length(Enum.uniq(exceptions)), do: raise("Duplicate exception")
    %{owners: owners, modules: modules, exceptions: MapSet.new(exceptions)}
  end

  defp rows(name) do
    Path.join(__DIR__, name <> ".txt") |> File.stream!() |> Enum.map(&String.split/1)
  end

  def allowed?(_, {from, "Ecto.Adapters.SQL", _}), do: from == "Ritmica.Repo"

  def allowed?(policy, {a, b, op}) do
    {source, _} = Map.fetch!(policy.modules, a)
    {target, exports} = Map.fetch!(policy.modules, b)

    cond do
      source == target ->
        true

      source == "Web" and b == "Ritmica.Access" and
          op in ~w(lock_organization/1 for_account/4 for_account_locked/5 for_account_in_block/5 for_account_in_block/6 run/4 run_locked/5 run_in_block/5 run_in_block/6 run_operator/2) ->
        false

      source == "Web" and b == "Ritmica.Customers" and
          op in ~w(with_entry_customer/6 with_selection/5 create_for_entry/5) ->
        false

      source == "Web" and b == "Ritmica.Media" and
          op in ~w(active_variant/3 active_variant/4 client_photo/2) ->
        false

      source == "Web" and target == "Core" and
          b not in ~w(Ritmica.ListPage Ritmica.Gettext Ritmica.Revision) ->
        false

      target not in Map.fetch!(policy.owners, source) ->
        false

      true ->
        exports != ["-"] and (op == "ref" or op in exports)
    end
  end

  def check(policy, names, edges) do
    known = MapSet.new(Map.keys(policy.modules))
    actual = MapSet.new(names)
    errors = diff("Unknown module", actual, known) ++ diff("Missing module", known, actual)

    if errors == [] do
      violations = MapSet.new(Enum.reject(edges, &allowed?(policy, &1)))

      diff("Forbidden", violations, policy.exceptions) ++
        diff("Stale exception", policy.exceptions, violations)
    else
      errors
    end
  end

  defp diff(label, a, b) do
    for item <- MapSet.difference(a, b), do: "#{label}: #{inspect(item)}"
  end
end

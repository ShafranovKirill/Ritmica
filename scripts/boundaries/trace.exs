defmodule BoundaryTrace do
  def collect do
    :ets.new(__MODULE__, [:named_table, :public, :set, write_concurrency: true])
    Mix.Task.run("compile", ["--force", "--warnings-as-errors", "--tracer", "BoundaryTrace"])
    rows = :ets.tab2list(__MODULE__)
    :ets.delete(__MODULE__)
    modules = for {{:module, m, file}} <- rows, into: %{}, do: {m, file}

    edges =
      for {{:edge, a, b, f}} <- rows,
          Map.has_key?(modules, a),
          Map.has_key?(modules, b) or b == Ecto.Adapters.SQL,
          do: {inspect(a), inspect(b), f}

    {modules, Enum.sort(edges)}
  end

  def trace(event, %{file: file, module: source}) when not is_nil(source) do
    case event do
      {:on_module, _, _} ->
        path = Path.relative_to_cwd(file)
        if String.starts_with?(path, "lib/"), do: save({:module, source, path})

      {kind, _, target, name, arity}
      when kind in [:remote_function, :remote_macro, :imported_function, :imported_macro] ->
        save({:edge, source, target, "#{name}/#{arity}"})

      {:import, _, target, _} ->
        save({:edge, source, target, "import"})

      {:alias_reference, _, target} ->
        save({:edge, source, target, "ref"})

      _ ->
        :ok
    end

    :ok
  end

  def trace(_, _), do: :ok

  defp save(row), do: :ets.insert(__MODULE__, {row})
end

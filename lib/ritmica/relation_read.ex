defmodule Ritmica.RelationRead do
  @moduledoc """
  Validates projections of rows already authorized by the owner. The capability
  is local to one synchronous dispatch. No continuation can reuse these rows.
  """
  alias Relix.Relations.{Observer, Sets}

  @accepted_groups [:a, :s, :p, :c, :d, :v, :m, :g]

  if Mix.env() == :test do
    defp defaults do
      case Application.get_env(:ritmica, :service_profile) do
        "on" -> Enum.uniq([:g | finance()])
        "off" -> List.delete(finance(), :g)
        _ -> finance()
      end
    end

    defp finance do
      case Application.get_env(:ritmica, :money_profile) do
        "on" -> Enum.uniq([:m | previous()])
        "off" -> List.delete(previous(), :m)
        _ -> previous()
      end
    end

    defp previous do
      case Application.get_env(:ritmica, :visits_profile) do
        "on" -> Enum.uniq([:v | @accepted_groups])
        "off" -> List.delete(@accepted_groups, :v)
        _ -> @accepted_groups
      end
    end

    def enabled?(group), do: group in Process.get({__MODULE__, :groups}, defaults())

    def during(groups, handler, fun) do
      old = Process.put({__MODULE__, :groups}, groups)
      observer = Process.put({__MODULE__, :observer}, handler)

      try do
        fun.()
      after
        Process.put({__MODULE__, :groups}, old || defaults())
        Process.put({__MODULE__, :observer}, observer)
      end
    end
  else
    def enabled?(group), do: Enum.member?(@accepted_groups, group)
  end

  defp dispatch(dir, key, op, data, run) do
    ref = make_ref()
    Process.put({__MODULE__, ref}, {key, op, data})

    try do
      Observer.measure(dir, key, op, Process.get({__MODULE__, :observer}), fn ->
        run.(%{projection: ref})
      end)
    after
      Process.delete({__MODULE__, ref})
    end
  end

  def take(ref, %{key: key, operation: op}) when is_reference(ref) do
    expected =
      case op do
        {:page, source, 100, nil} -> {:page, source, [limit: 100]}
        other -> other
      end

    case Process.delete({__MODULE__, ref}) do
      {^key, ^expected, data} -> {:ok, data}
      _ -> {:error, :forbidden}
    end
  end

  def take(_, _), do: {:error, :forbidden}

  # Compare every projected item, including order and optional fields. Check
  # global uniqueness across page boundaries. Empty reads still run a page.
  def pages(dir, query, source, items, origin \\ %{kind: :direct}) do
    # Relix already checks uniqueness within each answer.
    if length(items) <= 100 or length(Enum.uniq_by(items, & &1.target)) == length(items) do
      chunks = if length(items) <= 100, do: [items], else: Stream.chunk_every(items, 100)

      Enum.reduce_while(chunks, :ok, fn rows, _ ->
        page = %{items: rows, next: nil, origin: origin}

        result =
          dispatch(dir, query.key, {:page, source, [limit: 100]}, page, fn ctx ->
            dir.page(ctx, query, source, limit: 100)
          end)

        verify(result, page)
      end)
    else
      {:error, :invalid_reply}
    end
  end

  # Keep the domain's order. Each page contains only the authorized references.
  def references(dir, key, source, type, rows, fields \\ []) do
    if enabled?(:d) do
      items = references_at(rows, type, fields, 0)
      pages(dir, %{key: key, scope: :company}, source, items)
    else
      :ok
    end
  end

  def projected_rows(dir, key, source, type, rows, id) do
    items =
      Enum.with_index(rows, fn row, index ->
        %{target: {type, id.(row)}, fields: %{position: index}}
      end)

    pages(dir, %{key: key, scope: :company}, source, items)
  end

  # Build small projections directly instead of copying each domain struct
  # into a temporary map before adding its position.
  defp references_at([], _, _, _), do: []

  defp references_at([row | rest], type, fields, index) do
    projection =
      case fields do
        [] -> %{position: index}
        [key] -> %{key => Map.fetch!(row, key), position: index}
        keys -> Map.put(Map.take(row, keys), :position, index)
      end

    [%{target: {type, row.id}, fields: projection} | references_at(rest, type, fields, index + 1)]
  end

  def exists(dir, query, source, target, active) do
    value = %{value: active, origin: %{kind: :direct}}
    op = {:exists, source, target}

    case dispatch(dir, query.key, op, value, &dir.exists?(&1, query, source, target)) do
      {:ok, ^value} -> :ok
      {:error, _} = error -> error
      _ -> {:error, :invalid_reply}
    end
  end

  def count(dir, query, source, n, origin) do
    value = %{value: n, origin: origin}

    case dispatch(dir, query.key, {:count, source}, value, &dir.count(&1, query, source)) do
      {:ok, ^value} -> :ok
      {:error, _} = error -> error
      _ -> {:error, :invalid_reply}
    end
  end

  def grouped(dir, key, source, refs) do
    if length(refs) <= 2000 or length(Enum.uniq(refs)) == length(refs) do
      chunks = if length(refs) <= 2000, do: [refs], else: Stream.chunk_every(refs, 2000)

      Enum.reduce_while(chunks, :ok, fn part, _ ->
        verify_groups(dir, key, %{source => part})
      end)
    else
      {:error, :invalid_reply}
    end
  end

  # Keep empty sources. Only an exceptionally large grant list needs to
  # split a single source across several calls.
  def groups(dir, key, groups) do
    groups
    |> Stream.chunk_every(100)
    |> Enum.reduce_while(:ok, fn chunk, _ ->
      if Enum.sum(for {_, refs} <- chunk, do: length(refs)) <= 2000 do
        verify_groups(dir, key, Map.new(chunk))
      else
        case Enum.reduce_while(chunk, :ok, fn {source, refs}, _ ->
               case grouped(dir, key, source, refs) do
                 :ok -> {:cont, :ok}
                 error -> {:halt, error}
               end
             end) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end
    end)
  end

  defp verify_groups(dir, key, groups) do
    sources = Map.keys(groups)

    result =
      dispatch(dir, key, {:grouped, sources}, groups, &Sets.load(dir, &1, key, :grouped, sources))

    verify(result, groups)
  end

  defp verify({:ok, same}, same), do: {:cont, :ok}
  defp verify({:error, _} = error, _), do: {:halt, error}
  defp verify(_, _), do: {:halt, {:error, :invalid_reply}}
end

defmodule Ritmica.RelationRead do
  @moduledoc """
  Validates projections of rows already authorized by the owner. The capability
  is local to one synchronous dispatch. No continuation can reuse these rows.
  """
  alias Relix.Relations.{Observer, Preloaded, Sets}

  def observe(handler, fun) do
    previous = Process.put({__MODULE__, :observer}, handler)

    try do
      fun.()
    after
      Process.put({__MODULE__, :observer}, previous)
    end
  end

  defp dispatch(dir, key, op, data, run) do
    ref = make_ref()
    Process.put({__MODULE__, ref}, {key, op, data})

    try do
      Observer.measure(dir, key, op, observer(), fn ->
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

  # Position is assigned by the owner. For other sorts the provider opts in
  # only when the entire selection is in the declared native order.
  def preloaded(
        %{questions: questions, projections: fields, limits: limits} = catalog,
        ordered \\ []
      ) do
    questions =
      Enum.map(questions, fn q ->
        position =
          Map.has_key?(Map.get(fields, q.projection, %{}), :position) and
            q.ordering == [{:position, :asc, :last}, {:target_id, :asc, :last}]

        forms = Map.take(q.operations, [:exists, :count])

        forms =
          if position or q.key in ordered do
            Map.put(forms, :sequence, %{q.operations.page | limits: :sequence})
          else
            forms
          end

        if map_size(forms) == 0 do
          q
        else
          Map.put(q, :preloaded, %{
            operations:
              Map.new(forms, fn {action, profile} -> {action, %{profile | budget: 0}} end),
            required: Map.get(fields, q.projection, %{}) |> Map.keys() |> Enum.sort(),
            optional: [],
            comparison: if(position, do: :owner, else: :native)
          })
        end
      end)

    # A finite BEAM list has already been selected by its owner. Do not
    # impose the SQL page limit on complete exports or split their ID check.
    base = limits[:owner] || limits[:screen]

    %{
      catalog
      | questions: questions,
        limits: Map.put(limits, :sequence, %{base | items_max: 9_223_372_036_854_775_807})
    }
  end

  def projection_before?(_, left, right) do
    left.fields.position < right.fields.position or
      (left.fields.position == right.fields.position and left.target < right.target)
  end

  def observer, do: Process.get({__MODULE__, :observer})

  def authorize_projection(ref, %{} = request) when is_reference(ref) do
    case Process.delete({__MODULE__, :grant, ref}) do
      ^request -> :ok
      _ -> {:error, :forbidden}
    end
  end

  def authorize_projection(_, _), do: {:error, :forbidden}

  defp validate(dir, query, op, origin, result, opts) do
    ref = make_ref()

    with {:ok, request} <- Preloaded.prepare(dir, ref, query, op) do
      Process.put({__MODULE__, :grant, ref}, Map.put(request, :origin, origin))

      try do
        Preloaded.validate(
          dir,
          ref,
          query,
          op,
          result,
          [observer: observer()] ++ opts
        )
      after
        Process.delete({__MODULE__, :grant, ref})
      end
    end
  end

  def sequence(dir, query, source, rows, project) when is_list(rows) do
    origin = %{kind: :direct}
    # Only append a completion marker to a fully materialized owner selection.
    stream = Stream.concat(rows, [{:done, origin}])

    validate(dir, query, {:sequence, source}, origin, {:sequence, stream, origin},
      project: project,
      expected_count: length(rows)
    )
  end

  def references(dir, key, source, type, rows, fields \\ []) do
    sequence(dir, %{key: key, scope: :company}, source, rows, fn row, index ->
      projection =
        case fields do
          [] -> %{position: index}
          [field] -> %{field => Map.fetch!(row, field), position: index}
          keys -> Map.put(Map.take(row, keys), :position, index)
        end

      %{target: {type, row.id}, fields: projection}
    end)
  end

  def projected_rows(dir, key, source, type, rows, id) do
    sequence(dir, %{key: key, scope: :company}, source, rows, fn row, index ->
      %{target: {type, id.(row)}, fields: %{position: index}}
    end)
  end

  def exists(dir, query, source, target, active) do
    origin = %{kind: :direct}
    validate(dir, query, {:exists, source, target}, origin, %{value: active, origin: origin}, [])
  end

  def count(dir, query, source, n, origin) do
    validate(dir, query, {:count, source}, origin, %{value: n, origin: origin}, [])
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

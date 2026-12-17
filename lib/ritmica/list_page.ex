defmodule Ritmica.ListPage do
  @moduledoc """
  Bounded reads of already authorized, filtered queries with a unique final order key.
  Numbered pages work without totals. Count only to recover a stale offset after deletion.
  """
  import Ecto.Query
  alias Ritmica.Repo
  @size 30
  def size, do: @size
  def sizes, do: [10, 25, @size, 50, 100]

  def number(raw) when is_binary(raw) and byte_size(raw) <= 10 do
    case Integer.parse(raw) do
      {n, ""} -> number(n)
      _ -> 1
    end
  end

  def number(n) when is_integer(n) and n in 1..2_147_483_647, do: n
  def number(_), do: 1

  def read(ordered, requested, opts \\ []) do
    page = number(requested)

    case fetch(ordered, page, opts) do
      %{rows: []} when page > 1 ->
        count =
          ordered
          |> exclude(:select)
          |> exclude(:order_by)
          |> select([_], %{n: 1})
          |> subquery()
          |> Repo.aggregate(:count, opts)

        fetch(ordered, max(1, div(count + @size - 1, @size)), opts)

      result ->
        result
    end
  end

  defp fetch(query, page, opts) do
    {rows, extra} =
      query
      |> offset(^((page - 1) * @size))
      |> limit(^(@size + 1))
      |> Repo.all(opts)
      |> Enum.split(@size)

    %{page: page, rows: rows, more: extra != []}
  end

  def split(rows, size \\ @size) do
    {rows, extra} = Enum.split(rows, size)
    %{rows: rows, next: if(extra != [], do: List.last(rows).id)}
  end
end

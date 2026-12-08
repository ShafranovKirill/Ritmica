defmodule Ritmica.Reports.PersonalLayoutStore do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo

  def read(schema, key, defaults) do
    case Repo.get_by(schema, key) do
      nil -> {:ok, defaults}
      row -> {:ok, Map.take(row, Map.keys(defaults))}
    end
  end

  # Call inside the transaction that authorizes the account and its scope.
  def save(schema, key, defaults, expected, layout) do
    Repo.insert_all(schema, [Map.merge(defaults, Map.new(key))], on_conflict: :nothing)
    row = Repo.one!(from(p in schema, where: ^key, lock: "FOR UPDATE"))
    fields = Map.keys(defaults)
    current = Map.take(row, fields)

    cond do
      current == layout ->
        {:ok, current}

      current != expected ->
        {:error, {:layout_changed, current}}

      true ->
        with {:ok, saved} <- row |> Ecto.Changeset.change(layout) |> Repo.update(),
             do: {:ok, Map.take(saved, fields)}
    end
  end
end

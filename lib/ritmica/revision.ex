defmodule Ritmica.Revision do
  @moduledoc false
  def of(record), do: DateTime.to_iso8601(record.updated_at)

  def check(_, :any), do: :ok
  def check(nil, :new), do: :ok
  def check(nil, _), do: {:error, :stale_editor}

  def check(record, expected) do
    if of(record) == expected, do: :ok, else: {:error, :stale_editor}
  end
end

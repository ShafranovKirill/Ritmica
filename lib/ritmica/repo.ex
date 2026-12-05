defmodule Ritmica.Repo do
  use Ecto.Repo, otp_app: :ritmica, adapter: Ecto.Adapters.Postgres

  @doc false
  def revision(record), do: DateTime.to_iso8601(record.updated_at)

  @doc false
  def check_revision(_, :any), do: :ok
  def check_revision(nil, :new), do: :ok
  def check_revision(nil, _), do: {:error, :stale_editor}

  def check_revision(record, expected) do
    if revision(record) == expected, do: :ok, else: {:error, :stale_editor}
  end
end

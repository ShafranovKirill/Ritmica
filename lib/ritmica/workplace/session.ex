defmodule Ritmica.Workplace.Session do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:digest, :binary, autogenerate: false}
  @schema_prefix "public"
  schema "workplace_sessions" do
    field(:operator_digest, :binary, redact: true)
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:purpose, :string)
    field(:expires_at, :utc_datetime_usec)
    field(:revoked_at, :utc_datetime_usec)
  end
end

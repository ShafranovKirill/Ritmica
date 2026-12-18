defmodule Ritmica.DataExchange.Record do
  @moduledoc false
  use Ecto.Schema
  @kinds [:customers, :bookings]
  def kinds, do: @kinds

  schema "data_exchange_files" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:actor_id, :id)
    field(:kind, Ecto.Enum, values: @kinds)
    field(:operation, Ecto.Enum, values: [:import, :export])
    field(:fingerprint, :binary, redact: true)
    field(:content, :binary, redact: true)
    field(:result, :map)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

defmodule Ritmica.Notes.Note do
  use Ecto.Schema
  import Ecto.Changeset

  schema "notes" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:service_id, :id)
    field(:customer_id, :id)
    field(:booking_id, :id)
    field(:session_id, :id)
    field(:series_id, :id)
    field(:pass_id, :id)
    field(:certificate_id, :id)
    field(:revision, :integer, default: 1)
    field(:deleted_at, :utc_datetime_usec)
    field(:author_id, :id)
    field(:body, :string, redact: true)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(note, attrs) do
    note
    |> cast(attrs, [:body])
    |> validate_required(:body)
    |> validate_length(:body, max: 5_000)
  end
end

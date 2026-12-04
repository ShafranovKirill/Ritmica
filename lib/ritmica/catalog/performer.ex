defmodule Ritmica.Catalog.Performer do
  use Ecto.Schema
  import Ecto.Changeset

  schema "performers" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:name, :string)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(performer, attrs) do
    performer
    |> cast(attrs, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required(:name)
    |> validate_length(:name, max: 160)
  end
end

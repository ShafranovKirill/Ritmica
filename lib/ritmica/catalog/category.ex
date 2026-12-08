defmodule Ritmica.Catalog.Category do
  use Ecto.Schema
  import Ecto.Changeset

  schema "service_categories" do
    field(:branch_ids, {:array, :id}, default: [])
    field(:branch_visible, :boolean, virtual: true, default: true)
    field(:owner_branch_id, :id)
    field(:organization_id, :id)
    field(:position, :integer)
    field(:name, :string)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(category, attrs) do
    category
    |> cast(attrs, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required(:name)
    |> validate_length(:name, max: 160)
    |> unique_constraint([:owner_branch_id, :name], error_key: :name)
    |> unique_constraint([:organization_id, :name], error_key: :name)
  end
end

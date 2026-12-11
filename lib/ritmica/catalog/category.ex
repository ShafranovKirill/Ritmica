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
    field(:format, :string, load_in_query: false)
    field(:color, :string, load_in_query: false)
    field(:internal_description, :string, load_in_query: false)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(category, attrs) do
    # Existing mixed categories are split separately after operator review.
    fields = [:name, :color, :internal_description]
    fields = if is_nil(category.id), do: [:format | fields], else: fields

    category
    |> cast(attrs, fields)
    |> validate_inclusion(:format, ~w(individual group))
    |> update_change(:name, &String.trim/1)
    |> validate_required(:name)
    |> validate_length(:name, max: 160)
    |> unique_constraint([:owner_branch_id, :name], error_key: :name)
    |> unique_constraint([:organization_id, :name], error_key: :name)
  end
end

defmodule Ritmica.Catalog.Category do
  use Ecto.Schema
  import Ecto.Changeset

  schema "service_categories" do
    field(:branch_ids, {:array, :id}, default: [])
    field(:branch_visible, :boolean, virtual: true, default: true)
    field(:unified, :boolean, default: false)
    field(:owner_branch_id, :id)
    field(:organization_id, :id)
    field(:position, :integer)
    field(:translations, :map, default: %{})
    field(:name, :string)
    field(:format, :string, load_in_query: false)
    field(:color, :string, load_in_query: false)
    field(:internal_description, :string, load_in_query: false)
    timestamps(type: :utc_datetime_usec)
  end

  def with_details(query) do
    import Ecto.Query

    from(c in query,
      select_merge: %{
        format: fragment("to_jsonb(?) ->> 'format'", c),
        color: fragment("to_jsonb(?) ->> 'color'", c),
        internal_description: fragment("to_jsonb(?) ->> 'internal_description'", c)
      }
    )
  end

  def changeset(category, attrs) do
    category
    |> Ritmica.TextValidation.cast_text(attrs, [:name, :format, :color, :internal_description],
      name: 160,
      internal_description: 4000
    )
    |> validate_inclusion(:format, ~w(individual group))
    |> validate_format(:color, ~r/\A#[0-9a-fA-F]{6}\z/)
    |> validate_length(:internal_description, max: 4000)
    |> update_change(:name, &Ritmica.TextValidation.trim/1)
    |> Ritmica.BookingText.cast(attrs, name: 160)
    |> validate_required(:name)
    |> validate_length(:name, max: 160)
    |> unique_constraint([:owner_branch_id, :name], error_key: :name)
    |> unique_constraint([:organization_id, :name], error_key: :name)
  end
end

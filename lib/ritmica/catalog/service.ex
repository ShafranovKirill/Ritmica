defmodule Ritmica.Catalog.Service do
  use Ecto.Schema
  import Ecto.Changeset

  schema "services" do
    field(:owner_branch_id, :id)
    field(:organization_id, :id)
    field(:category_id, :id)
    field(:name, :string)
    field(:public_description, :string)
    field(:public_name_en, :string)
    field(:photo_data, :string, load_in_query: false)
    field(:duration_minutes, :integer)
    field(:buffer_before_minutes, :integer, default: 0)
    field(:buffer_after_minutes, :integer, default: 0)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(service, attrs) do
    service
    |> cast(attrs, [
      :category_id,
      :name,
      :public_description,
      :public_name_en,
      :photo_data,
      :duration_minutes,
      :buffer_before_minutes,
      :buffer_after_minutes
    ])
    |> update_change(:name, &String.trim/1)
    |> update_change(:public_name_en, &String.trim/1)
    |> validate_required([
      :category_id,
      :name,
      :duration_minutes,
      :buffer_before_minutes,
      :buffer_after_minutes
    ])
    |> validate_length(:name, max: 160)
    |> validate_length(:public_name_en, max: 160)
    |> validate_length(:public_description, max: 2000)
    |> validate_length(:photo_data, max: 700_000)
    |> validate_format(:photo_data, ~r/\Adata:image\/(?:png|jpeg|webp);base64,[A-Za-z0-9+\/=]+\z/)
    |> validate_number(:duration_minutes, greater_than: 0, less_than_or_equal_to: 2_147_483_647)
    |> validate_number(:buffer_before_minutes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
    |> validate_number(:buffer_after_minutes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
    |> foreign_key_constraint(:category_id)
  end
end

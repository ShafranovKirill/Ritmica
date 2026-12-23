defmodule Ritmica.Catalog.Performer do
  use Ecto.Schema
  import Ecto.Changeset

  schema "performers" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:translations, :map, default: %{})
    field(:name, :string)
    field(:booking_visible, :boolean, default: true)
    field(:public_description, :string)
    field(:schedule_color, :string, load_in_query: false)
    field(:position, :string)
    field(:specialization, :string)
    field(:photo_data, :string, load_in_query: false)
    field(:thumbnail_data, :string)
    field(:dismissed_at, :utc_datetime_usec)
    field(:dismissed, :boolean, default: false)
    field(:archived, :boolean, default: false)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(performer, attrs) do
    performer
    |> Ritmica.TextValidation.cast_text(
      attrs,
      [
        :name,
        :booking_visible,
        :public_description,
        :position,
        :schedule_color,
        :specialization,
        :photo_data
      ],
      name: 160,
      public_description: 40000,
      position: 160,
      specialization: 160
    )
    |> update_change(:name, &Ritmica.TextValidation.trim/1)
    |> validate_format(:schedule_color, ~r/\A#[0-9a-fA-F]{6}\z/)
    |> Ritmica.BookingText.cast(attrs,
      name: 160,
      position: 160,
      specialization: 160,
      public_description: 40000
    )
    |> validate_required(:name)
    |> validate_length(:name, max: 160)
    |> validate_length(:public_description, max: 40_000)
    |> validate_length(:position, max: 160)
    |> validate_length(:specialization, max: 160)
    |> validate_length(:photo_data, max: 700_000)
    |> validate_format(:photo_data, ~r/\Adata:image\/(?:png|jpeg|webp);base64,[A-Za-z0-9+\/=]+\z/)
    |> prepare_changes(&prepare_thumbnail/1)
  end

  defp prepare_thumbnail(changeset) do
    case fetch_change(changeset, :photo_data) do
      :error ->
        changeset

      {:ok, nil} ->
        put_change(changeset, :thumbnail_data, nil)

      {:ok, photo} ->
        case Ritmica.Media.ImageVariants.staff_thumbnail(photo) do
          {:ok, thumbnail} -> put_change(changeset, :thumbnail_data, thumbnail)
          _ -> add_error(changeset, :photo_data, "is invalid")
        end
    end
  end
end

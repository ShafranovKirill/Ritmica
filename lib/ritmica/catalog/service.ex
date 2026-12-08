defmodule Ritmica.Catalog.Service do
  use Ecto.Schema
  import Ecto.Changeset

  @max_money 9_223_372_036_854_775_807
  @reminders for(day <- 7..31, do: "#{day}d") ++
               for(
                 week <- [5, 6, 7, 8, 9, 10, 11, 12, 14, 15, 16, 17, 18, 19, 20],
                 do: "#{week}w"
               ) ++
               ~w(2m 3m 4m 6m 12m)

  schema "services" do
    field(:branch_visible, :boolean, virtual: true, default: true)
    field(:owner_branch_id, :id)
    field(:organization_id, :id)
    field(:category_id, :id)
    field(:name, :string)
    field(:public_description, :string)
    field(:public_name_en, :string)
    field(:public_name, :string)
    field(:public_description_html, :string)
    field(:price_min_minor, :integer, default: 0)
    field(:price_max_minor, :integer)
    field(:service_type, :string, default: "individual")
    field(:capacity, :integer)
    field(:trial_enabled, :boolean, default: false)
    field(:trial_price_minor, :integer)
    field(:prepayment_required, :boolean, default: false)
    field(:pass_required, :boolean, default: false)
    field(:auto_redeem, :boolean, default: false)
    field(:receipt_name, :string)
    field(:reminder_interval, :string)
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
      :public_name,
      :public_description_html,
      :price_min_minor,
      :price_max_minor,
      :service_type,
      :capacity,
      :trial_enabled,
      :trial_price_minor,
      :prepayment_required,
      :pass_required,
      :auto_redeem,
      :receipt_name,
      :reminder_interval,
      :photo_data,
      :duration_minutes,
      :buffer_before_minutes,
      :buffer_after_minutes
    ])
    |> update_change(:name, &trim_name/1)
    |> update_change(:public_name, &trim_name/1)
    |> update_change(:public_name_en, &trim_name/1)
    |> update_change(:receipt_name, &trim_name/1)
    |> validate_required([
      :name,
      :duration_minutes,
      :buffer_before_minutes,
      :buffer_after_minutes
    ])
    |> validate_required([
      :price_min_minor,
      :service_type,
      :trial_enabled,
      :prepayment_required,
      :pass_required,
      :auto_redeem
    ])
    |> validate_length(:public_name, max: 160)
    |> validate_length(:receipt_name, max: 160)
    |> validate_length(:public_description_html, max: 40_000)
    |> validate_inclusion(:reminder_interval, @reminders)
    |> validate_inclusion(:service_type, ["individual", "group"])
    |> validate_settings()
    |> validate_length(:name, max: 160)
    |> validate_length(:public_name_en, max: 160)
    |> validate_length(:public_description, max: 2000)
    |> validate_length(:photo_data, max: 700_000)
    |> validate_change(:photo_data, fn :photo_data, image ->
      if Ritmica.Catalog.Photo.valid_data_url?(image), do: [], else: [photo_data: "is invalid"]
    end)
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

  defp trim_name(nil), do: nil
  defp trim_name(name), do: String.trim(name)

  defp validate_settings(changeset) do
    changeset =
      if get_field(changeset, :service_type) == "group" do
        changeset
        |> validate_required([:capacity])
        |> validate_number(:capacity, greater_than: 0, less_than_or_equal_to: 2_147_483_647)
      else
        put_change(changeset, :capacity, nil)
      end

    changeset =
      if get_field(changeset, :trial_enabled) do
        changeset
        |> validate_required([:trial_price_minor])
        |> validate_number(:trial_price_minor,
          greater_than_or_equal_to: 0,
          less_than_or_equal_to: @max_money
        )
      else
        put_change(changeset, :trial_price_minor, nil)
      end

    min_price = get_field(changeset, :price_min_minor)
    max_price = get_field(changeset, :price_max_minor)

    changeset =
      changeset
      |> validate_number(:price_min_minor,
        greater_than_or_equal_to: 0,
        less_than_or_equal_to: @max_money
      )
      |> validate_number(:price_max_minor,
        greater_than_or_equal_to: 0,
        less_than_or_equal_to: @max_money
      )

    if is_integer(min_price) and is_integer(max_price) and max_price < min_price,
      do:
        add_error(changeset, :price_max_minor, "must be greater than or equal to %{number}",
          number: min_price
        ),
      else: changeset
  end
end

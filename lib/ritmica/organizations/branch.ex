defmodule Ritmica.Organizations.Branch do
  use Ecto.Schema
  import Ecto.Changeset

  schema "branches" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:time_zone, :string)
    field(:address, :string)
    field(:phone, :string)
    field(:logo_data, :string, load_in_query: false)
    field(:description, :string, load_in_query: false)
    field(:default, :boolean, default: false)
    field(:booking_step_minutes, :integer, default: 15)
    field(:booking_horizon_days, :integer, default: 60)
    field(:booking_notice_minutes, :integer, default: 0)
    field(:cancellation_notice_minutes, :integer, default: 0)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(branch, attrs) do
    fields = [
      :booking_step_minutes,
      :booking_horizon_days,
      :booking_notice_minutes,
      :cancellation_notice_minutes
    ]

    branch
    |> cast(attrs, [:name, :time_zone, :address, :phone, :logo_data, :description | fields])
    |> Ritmica.Customers.Phone.normalize_change()
    |> validate_length(:description, max: 30_000)
    |> validate_change(:logo_data, fn :logo_data, image ->
      if Ritmica.Catalog.Photo.valid_data_url?(image), do: [], else: [logo_data: "is invalid"]
    end)
    |> validate_required(fields)
    |> validate_number(:booking_step_minutes, greater_than: 0, less_than_or_equal_to: 1440)
    |> validate_number(:booking_horizon_days,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
    |> validate_number(:booking_notice_minutes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
    |> validate_number(:cancellation_notice_minutes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name, :time_zone])
    |> validate_length(:name, max: 160)
    |> validate_length(:address, max: 255)
    |> validate_change(:time_zone, fn :time_zone, zone ->
      case DateTime.now(zone) do
        {:ok, _} -> []
        {:error, _} -> [time_zone: "must be an IANA time zone"]
      end
    end)
  end
end

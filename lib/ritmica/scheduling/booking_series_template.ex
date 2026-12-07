defmodule Ritmica.Scheduling.BookingSeriesTemplate do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  schema "booking_series_templates" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:name, :string)
    field(:frequency, :string)
    field(:interval, :integer)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(template, attrs) do
    template
    |> cast(attrs, [:name, :frequency, :interval])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name, :frequency, :interval])
    |> validate_length(:name, max: 100)
    |> validate_inclusion(:frequency, ~w(day week month))
    |> validate_number(:interval, greater_than: 0, less_than_or_equal_to: 365)
    |> unique_constraint([:branch_id, :name])
  end
end

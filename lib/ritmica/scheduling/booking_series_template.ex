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
    field(:weekdays, {:array, :integer}, default: [])
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(template, attrs) do
    template
    |> Ritmica.TextValidation.cast_text(attrs, [:name, :frequency, :interval, :weekdays],
      name: 100
    )
    |> update_change(:name, &Ritmica.TextValidation.trim/1)
    |> validate_required([:name, :frequency, :interval])
    |> validate_length(:name, max: 100)
    |> validate_inclusion(:frequency, ~w(day week month))
    |> validate_number(:interval, greater_than: 0, less_than_or_equal_to: 365)
    |> validate_change(:weekdays, fn :weekdays, days ->
      if Enum.uniq(days) == days and Enum.all?(days, &(&1 in 1..7)),
        do: [],
        else: [weekdays: "invalid weekdays"]
    end)
    |> unique_constraint([:branch_id, :name])
  end
end

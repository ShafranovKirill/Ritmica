defmodule Ritmica.Scheduling.Rule do
  use Ecto.Schema
  import Ecto.Changeset

  schema "schedule_rules" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:kind, Ecto.Enum, values: [:shift, :break, :closed, :skip_break])
    field(:source_rule_id, :id)
    field(:class_series_id, :id)
    field(:day, :date)
    field(:weekday, :integer)
    field(:starts_at, :time)
    field(:ends_at, :time)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(rule, attrs) do
    rule
    |> cast(attrs, [:kind, :day, :weekday, :starts_at, :ends_at])
    |> validate_required(:kind)
    |> validate_number(:weekday, greater_than_or_equal_to: 1, less_than_or_equal_to: 7)
    |> validate_day()
    |> validate_times()
  end

  defp validate_day(changeset) do
    case {get_field(changeset, :day), get_field(changeset, :weekday)} do
      {nil, nil} ->
        add_error(changeset, :day, "provide day or weekday")

      {%Date{}, weekday} when not is_nil(weekday) ->
        add_error(changeset, :day, "provide only one")

      _ ->
        changeset
    end
  end

  defp validate_times(changeset) do
    case get_field(changeset, :kind) do
      :closed -> changeset |> put_change(:starts_at, nil) |> put_change(:ends_at, nil)
      :skip_break -> validate_required(changeset, [:day, :source_rule_id])
      _ -> validate_required(changeset, [:starts_at, :ends_at])
    end
  end
end

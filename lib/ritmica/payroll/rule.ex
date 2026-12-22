defmodule Ritmica.Payroll.Rule do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  schema "payroll_rules" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:starts_on, :date)
    field(:ends_on, :date)
    field(:description, :string)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(org, attrs) do
    changeset =
      %__MODULE__{organization_id: org}
      |> Ritmica.TextValidation.cast_text(attrs, [:name, :starts_on, :ends_on, :description],
        name: 120,
        description: 1000
      )
      |> update_change(:name, &Ritmica.TextValidation.trim/1)
      |> validate_required([:name, :starts_on])
      |> validate_length(:name, max: 120)
      |> validate_length(:description, max: 1000)

    changeset =
      case {get_field(changeset, :starts_on), get_field(changeset, :ends_on)} do
        {%Date{} = start, %Date{} = stop} ->
          if Date.before?(stop, start),
            do: add_error(changeset, :ends_on, "must be on or after the start"),
            else: changeset

        _ ->
          changeset
      end

    changeset
    |> unique_constraint([:organization_id, :name, :starts_on],
      error_key: :name,
      name: :payroll_rule_identity
    )
  end
end

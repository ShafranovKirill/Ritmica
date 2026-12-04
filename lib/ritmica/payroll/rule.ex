defmodule Ritmica.Payroll.Rule do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  alias Ritmica.Repo

  schema "payroll_rules" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:starts_on, :date)
    field(:ends_on, :date)
    field(:description, :string)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def create(org, attrs) do
    changeset =
      %__MODULE__{organization_id: org}
      |> cast(attrs, [:name, :starts_on, :ends_on, :description])
      |> update_change(:name, &String.trim/1)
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

    case apply_action(changeset, :insert) do
      {:ok, rule} ->
        filters = [organization_id: org, name: rule.name, starts_on: rule.starts_on]

        case Repo.get_by(__MODULE__, filters) do
          %{ends_on: finish, description: desc} = previous
          when finish == rule.ends_on and desc == rule.description ->
            {:ok, previous}

          _ ->
            changeset
            |> unique_constraint([:organization_id, :name, :starts_on],
              error_key: :name,
              name: :payroll_rule_identity
            )
            |> Repo.insert()
        end

      error ->
        error
    end
  end
end

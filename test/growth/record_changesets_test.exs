defmodule Ritmica.RecordChangesetsTest do
  use ExUnit.Case, async: true
  alias Ritmica.{Payroll.Rule, StaffPersonnel, Organizations.Onboarding}

  test "rule assignment, dates and normalization do not require a repository" do
    attrs = %{name: "  Fixed  ", starts_on: ~D[2026-01-02], organization_id: 42}

    assert {:ok, %Rule{name: "Fixed", organization_id: 1}} =
             Rule.changeset(1, attrs) |> Ecto.Changeset.apply_action(:insert)

    assert Rule.changeset(1, Map.put(attrs, :ends_on, ~D[2026-01-01])).errors[:ends_on]

    for name <- [nil, [], <<255>>, "x\0"],
        do: assert(Rule.changeset(1, %{attrs | name: name}).errors[:name])
  end

  test "employment details keep the trusted target and redact private fields" do
    record = %StaffPersonnel{organization_id: 1, performer_id: 2}

    changes =
      StaffPersonnel.changeset(record, %{
        first_name: "Hidden",
        organization_id: 3,
        performer_id: 4
      })

    assert {:ok, %{organization_id: 1, performer_id: 2, first_name: "Hidden"} = saved} =
             Ecto.Changeset.apply_action(changes, :insert)

    refute inspect(saved) =~ "Hidden"
    assert StaffPersonnel.changeset(record, %{first_name: []}).errors[:first_name]
  end

  test "back navigation accepts incomplete drafts while next validates the name" do
    for data <- [%{}, %{"name" => " "}, %{"name" => []}] do
      assert :ok = Onboarding.validate_wizard(data, 1, :back)
      assert {:error, {:invalid_field, :name}} = Onboarding.validate_wizard(data, 1, :next)
    end
  end
end

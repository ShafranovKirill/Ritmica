defmodule Ritmica.StaffPersonnelTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Catalog, Identity, StaffPersonnel}

  test "personnel details stay inside the organization and follow a member linked to a staff card" do
    s = studio()
    other = business(s.operator, "other")
    employee = account()
    member = grant(s.owner, s.org, employee, :admin, [s.branch])
    target = {:member, member.id}

    fields = %{
      "first_name" => "Елена",
      "passport" => "Тестовый документ",
      "hired_on" => "2026-03-01",
      "gender" => "female",
      "phone" => "8 (912) 112-21-23",
      "tax_id" => "000000000001"
    }

    assert {:ok, row} = StaffPersonnel.save(s.owner.id, s.org.id, :network, target, fields, :new)

    %{rows: [[stored_passport, stored_tax_id]]} =
      Ecto.Adapters.SQL.query!(
        Repo,
        "SELECT passport, tax_id FROM staff_personnel WHERE id = $1",
        [row.id]
      )

    refute stored_passport == fields["passport"]
    refute stored_tax_id == fields["tax_id"]
    assert row.hired_on == ~D[2026-03-01]
    assert row.gender == :female
    assert row.phone == "+79121122123"

    assert {:error, :stale_editor} =
             StaffPersonnel.save(s.owner.id, s.org.id, :network, target, fields, :new)

    assert {:error, _} = StaffPersonnel.read(employee.id, s.org.id, s.branch.id, target)
    assert {:error, _} = StaffPersonnel.read(other.owner.id, other.org.id, :network, target)

    assert {:error, _} =
             StaffPersonnel.save(
               employee.id,
               s.org.id,
               :network,
               target,
               fields,
               Repo.revision(row)
             )

    p = performer(s)
    {:ok, _} = Catalog.link_performer_account(s.owner.id, s.org.id, p.id, employee.id)

    assert {:ok, ^row} =
             StaffPersonnel.read(s.owner.id, s.org.id, s.branch.id, {:performer, p.id})

    assert {:ok, _} = Identity.dismiss_staff(s.owner.id, s.org.id, {:performer, p.id})
    assert {:ok, ^row} = StaffPersonnel.read(s.owner.id, s.org.id, :network, target)

    assert {:error, :forbidden} =
             StaffPersonnel.save(
               s.owner.id,
               s.org.id,
               :network,
               target,
               fields,
               Repo.revision(row)
             )
  end

  test "staff without workplace accounts have independent personnel records" do
    s = studio()
    first = {:performer, performer(s, "One").id}
    second = {:performer, performer(s, "Two").id}

    assert {:error, %Ecto.Changeset{}} =
             StaffPersonnel.save(
               s.owner.id,
               s.org.id,
               :network,
               first,
               %{"gender" => "invalid"},
               :new
             )

    assert {:ok, row} =
             StaffPersonnel.save(
               s.owner.id,
               s.org.id,
               :network,
               first,
               %{"insurance_number" => "000-000-000 00"},
               :new
             )

    assert {:ok, %{insurance_number: nil}} =
             StaffPersonnel.read(s.owner.id, s.org.id, :network, second)

    assert {:ok, %{insurance_number: nil}} =
             StaffPersonnel.save(
               s.owner.id,
               s.org.id,
               :network,
               first,
               %{"insurance_number" => ""},
               Repo.revision(row)
             )
  end
end

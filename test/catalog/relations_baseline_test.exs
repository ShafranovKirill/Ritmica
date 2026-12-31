defmodule Ritmica.CatalogRelationsBaselineTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Catalog, Identity}

  test "assignments, visibility and readable people are independent" do
    s = provisioned_studio("relations-scope")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    other = add_branch(s)
    id = s.service.id
    person = performer(s)
    {:ok, _} = Catalog.replace_assignments(a, o, :service, id, [b, other.id], :any, nil)
    {:ok, _} = Catalog.set_branch_visibility(a, o, b, :service, id, false)
    assert {:ok, %{^id => branches}} = Catalog.assignments(a, o, :service)
    assert Enum.sort(branches) == Enum.sort([b, other.id])

    assert {:ok, [%{id: ^id, branch_visible: false}]} =
             Catalog.branch_service_definitions(a, o, b)

    assert {:ok, people} = Catalog.branch_performers(a, o, b)
    assert Enum.map(people, & &1.id) == [person.id]

    local = account("Local")
    grant(s.owner, s.org, local, :admin, [s.branch])
    assert {:error, _} = Catalog.branch_performers(local.id, o, other.id)
    outsider = account("Outsider")
    assert {:error, _} = Catalog.assignments(outsider.id, o, :service)
    editor = account("Editor")
    grant(s.owner, s.org, editor, :admin, [], all_branches: true)
    flags = %{"network_catalog" => true, "catalog" => false, "edit_branch" => false}
    {:ok, :admin} = Identity.update_role(s.operator.id, o, :admin, flags, :any)
    assert {:ok, cards} = Catalog.service_placements(editor.id, o, id, :network)
    assert %{people: [], staff_readable: false} = Map.fetch!(cards, b)
    assert {:error, :forbidden} = Catalog.branch_performers(editor.id, o, b)
  end
end

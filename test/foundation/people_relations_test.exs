defmodule Ritmica.PeopleRelationsTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures
  alias Ritmica.{Catalog, CRM, Customers, Identity, Organizations, RelationRead, Spaces}

  @previous [:a, :s, :p, :c]
  @combined @previous ++ [:d]

  test "future locations, operator scope and revoked grants survive both switches" do
    s = provisioned_studio("people-grants")
    owner = s.owner.id
    org = s.org.id
    b = s.branch.id
    explicit = account()
    all = account()
    grant(s.owner, s.org, explicit, :admin, [s.branch])
    grant(s.owner, s.org, all, :admin, [], all_branches: true)
    east = add_branch(s)
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:crm])
    {:ok, segment} = CRM.save_segment(owner, org, "New", %{"stage" => "new"})

    for groups <- [@previous, [:d], @combined, @previous] do
      RelationRead.during(groups, nil, fn ->
        assert {:ok, [%{id: ^b}]} = Organizations.list_branches(explicit.id, org)
        assert {:ok, locations} = Organizations.list_branches(all.id, org)
        assert Enum.map(locations, & &1.id) == [b, east.id]
        assert {:ok, ^locations} = Organizations.list_branches(owner, org)
        assert {:error, _} = Organizations.get_for_operator(owner, org)
        assert {:ok, %{id: ^org}} = Organizations.get_for_operator(s.operator.id, org)
      end)
    end

    RelationRead.during(@combined, nil, fn ->
      assert {:ok, _} = Identity.revoke_member(owner, org, explicit.id)
    end)

    a = explicit.id

    for groups <- [@combined, @previous, [:d], []] do
      RelationRead.during(groups, nil, fn ->
        assert {:ok, []} = Organizations.list_for_account(a)
        assert {:error, _} = Organizations.list_branches(a, org)
        assert {:error, _} = Identity.team(a, org)
        assert {:error, _} = Customers.get(a, org, s.customer.id)
        assert {:error, _} = Customers.search_phone(a, org, s.customer.phone)
        assert {:error, _} = Customers.list_consents(a, org, s.customer.id)
        assert {:error, _} = Catalog.assignments(a, org, :service)
        assert {:error, _} = Spaces.list_spaces(a, org, b)
        assert {:error, _} = Catalog.branch_performers(a, org, b)
        assert {:error, _} = CRM.segment_members(a, org, segment.id, 20, 0)
      end)
    end
  end

  test "invitation belongs to its recipient and a revoked token cannot be reused" do
    s = provisioned_studio("people-invites")
    org = s.org.id
    a = s.owner.id
    user = account()

    RelationRead.during(@combined, nil, fn ->
      assert {:ok, invite} = Identity.invite(a, org, user.id, :admin, [s.branch.id])
      assert {:error, _} = Identity.accept_invitation(account().id, invite.token)
      assert {:ok, _} = Identity.revoke_invitation(a, org, invite.id)
      assert {:error, _} = Identity.accept_invitation(user.id, invite.token)
      grant(s.owner, s.org, user, :admin, [s.branch])
      assert {:error, _} = Identity.accept_invitation(user.id, invite.token)
      assert {:ok, team} = Identity.team(a, org)
      assert length(team.members) == 2
    end)
  end

  test "owner projections are one use and cannot be requested by supplying an actor" do
    for provider <- [
          Ritmica.Access.Relations,
          Identity.Relations,
          Ritmica.Setup.Relations,
          Organizations.Relations,
          Customers.Relations
        ] do
      assert {:error, :forbidden} = provider.read(%{actor: 1}, %{})

      assert {:error, :forbidden} =
               provider.read(%{projection: make_ref()}, %{key: :unknown, operation: :unknown})
    end
  end
end

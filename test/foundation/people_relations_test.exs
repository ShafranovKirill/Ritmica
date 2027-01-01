defmodule Ritmica.PeopleRelationsTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures
  alias Ritmica.{Catalog, CRM, Customers, Identity, Organizations, RelationRead, Spaces}

  alias RitmicaWeb.StudioLive.CatalogSection.CatalogRead

  @previous [:a, :s, :p, :c]
  @combined @previous ++ [:d]

  test "team read requires manage and forbids writes inside the authorized scope" do
    s = provisioned_studio("team-read")
    org = s.org.id
    assert {:error, _} = Ritmica.Access.read_team(account().id, org, fn _ -> flunk() end)

    assert_raise ArgumentError, "write during journal read", fn ->
      Ritmica.Access.read_team(s.owner.id, org, fn _ ->
        Ritmica.Repo.insert!(%Ritmica.Identity.Membership{})
      end)
    end
  end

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
        info = %{"service_info" => to_string(s.service.id)}
        assert {:error, _} = Catalog.service_placements(a, org, s.service.id, :network)
        assert {:error, _} = Catalog.service_placements(a, org, s.service.id, b)
        assert {:error, _} = Catalog.list_offerings(a, org, b)

        for params <- [%{}, info, %{"service" => to_string(s.service.id)}] do
          assert {:error, _} = CatalogRead.load_network(a, org, params, nil)
          assert {:error, _} = CatalogRead.load_branch(a, org, s.branch, params)
        end

        assert {:error, _} = CRM.segment_directory(a, org)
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

defmodule Ritmica.PeopleEffectsTest do
  use ExUnit.Case, async: false
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures
  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.{Identity, Organizations, RelationRead, Repo}
  @previous [:a, :s, :p, :c]
  @combined @previous ++ [:d]

  test "each invitation lifecycle uses an independent sandbox and preserves SQL, locks and audit" do
    handler = make_ref()
    :ok = :telemetry.attach(handler, [:ritmica, :repo, :query], &__MODULE__.observe/4, self())
    on_exit(fn -> :telemetry.detach(handler) end)

    profiles =
      for groups <- [@previous, [:d], @combined, @previous] do
        :ok = Sandbox.checkout(Repo)

        try do
          s = provisioned_studio("people-effects")
          user = account()
          owner = s.owner.id
          org = s.org.id
          b = s.branch.id

          {:ok, initial} = Ritmica.Audit.list_for_organization(owner, org)
          Process.put(:statements, [])

          RelationRead.during(groups, nil, fn ->
            assert {:ok, invite} = Identity.invite(owner, org, user.id, :admin, [b, b])
            assert {:ok, _} = Identity.accept_invitation(user.id, invite.token)

            assert {:error, :invalid_invitation} =
                     Identity.accept_invitation(user.id, invite.token)

            assert {:error, :already_member} = Identity.invite(owner, org, user.id, :admin, [b])
            assert {:ok, [%{id: ^b}]} = Organizations.list_branches(user.id, org)
            assert {:ok, _} = Identity.revoke_member(owner, org, user.id)
            assert {:error, _} = Organizations.list_branches(user.id, org)
            sql = Process.delete(:statements)
            assert Enum.any?(sql, &String.contains?(&1, "FOR NO KEY UPDATE"))
            {:ok, events} = Ritmica.Audit.list_for_organization(owner, org)
            changes = Enum.drop(events, length(initial))
            actions = ~w(invitation.issued invitation.accepted membership.revoked)
            assert for(event <- changes, event.action in actions, do: event.action) == actions
            statements = Enum.map(sql, &String.replace(&1, ~r/org_[0-9]+/, "org_fixture"))
            {statements, Enum.map(changes, &{&1.action, &1.operation})}
          end)
        after
          :ok = Sandbox.checkin(Repo)
        end
      end

    assert length(Enum.uniq(profiles)) == 1
  end

  def observe(_, _, %{query: query}, pid) when pid == self() do
    if sql = Process.get(:statements), do: Process.put(:statements, [query | sql])
  end

  def observe(_, _, _, _), do: :ok
end

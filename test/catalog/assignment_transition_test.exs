defmodule Ritmica.Catalog.AssignmentTransitionTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Audit, Catalog, Identity, RelationRead, Repo}
  alias Ritmica.Catalog.RelationDirectory

  for mode <- [[], [:services], [:a]] do
    @mode mode
    test "review, rollback, withdrawal and reuse in #{inspect(mode)}" do
      s = provisioned_studio("assignment-review")
      a = s.owner.id
      o = s.org.id
      b = s.branch.id
      other = add_branch(s)
      id = s.service.id
      p = performer(s).id
      observe = fn event -> send(self(), event.key) end

      RelationRead.during(@mode, observe, fn ->
        {:ok, [category]} = Catalog.list_categories(a, o)
        revision = Repo.revision(category)

        assert {:error, :category_in_use} =
                 Catalog.delete_category(a, o, nil, category.id, revision)

        attrs = %{name: "Changed"}

        assert {:error, :invalid_selection} =
                 Catalog.save_network_category(a, o, category, attrs, [other.id], revision)

        assert {:ok, [^category]} = Catalog.list_categories(a, o)

        for {kind, item, table, column} <- [
              {:service, id, "service_branches", "service_id"},
              {:performer, p, "performer_branches", "performer_id"}
            ] do
          {:ok, review} = Catalog.preview_assignments(a, o, kind, item, [], :any)

          assert {:error, :review_assignments} =
                   Catalog.replace_assignments(a, o, kind, item, [], :any, "wrong")

          assert {:ok, %{^item => [^b]}} = Catalog.assignments(a, o, kind)

          assert {:ok, saved} =
                   Catalog.replace_assignments(a, o, kind, item, [], :any, review.token)

          assert {:ok, %{}} = Catalog.assignments(a, o, kind)
          assert {:ok, ^saved} = Catalog.replace_assignments(a, o, kind, item, [], :any, nil)

          sql = "SELECT active FROM org_#{o}.#{table} WHERE #{column}=$1 AND branch_id=$2"
          assert [[false]] = Repo.query!(sql, [item, b]).rows
          assert {:ok, _} = Catalog.replace_assignments(a, o, kind, item, [b, b], :any, nil)
          assert [[true]] = Repo.query!(sql, [item, b]).rows
          assert {:ok, events} = Audit.list_for_organization(a, o)
          assert Enum.count(events, &(&1.action == "#{kind}.branch_withdrawn")) == 1
        end

        assert_paths(@mode)
      end)
    end
  end

  defp assert_paths([]), do: refute_received({:catalog, _})

  defp assert_paths(mode) do
    assert_received {:catalog, :category_services}
    assert_received {:catalog, :category_assignments}
    assert_received {:catalog, :category_locations}
    assert_received {:catalog, :service_locations}
    if mode == [:a], do: assert_received({:catalog, :performer_locations})
  end

  test "schedule membership keeps the same result and query count after withdrawal" do
    s = provisioned_studio("assignment-schedule")
    a = s.owner.id
    o = s.org.id
    p = performer(s).id

    for expected <- [true, false] do
      unless expected do
        {:ok, review} = Catalog.preview_assignments(a, o, :performer, p, [], :any)
        {:ok, _} = Catalog.replace_assignments(a, o, :performer, p, [], :any, review.token)
      end

      counts =
        for groups <- [[], [:a], []] do
          read = fn ->
            Ritmica.Access.run(a, o, :manage, fn _ ->
              {:ok, Ritmica.Scheduling.Scope.assigned?(s.branch, p)}
            end)
          end

          observer = fn event -> send(self(), {event.key, event.action}) end

          {{:ok, ^expected}, _, sql} =
            RelationRead.during(groups, observer, fn ->
              Ritmica.QueryProbe.capture(read, self())
            end)

          if groups == [:a], do: assert_received({{:catalog, :performer_locations}, :exists})
          length(sql)
        end

      assert [_] = Enum.uniq(counts)
    end
  end

  test "local access cannot read maps, cross companies, count or survive revocation" do
    s = provisioned_studio("assignment-private")
    other = provisioned_studio("assignment-foreign")
    b = s.branch.id
    o = s.org.id
    p = performer(s)
    local = account()
    grant(s.owner, s.org, local, :admin, [s.branch])
    second = add_branch(s)
    assert s.service.id == other.service.id

    for mode <- [[], [:services], [:a], []] do
      RelationRead.during(mode, nil, fn ->
        assert {:ok, [row]} = Catalog.branch_performers(local.id, o, b)
        assert row.id == p.id
        assert {:error, _} = Catalog.branch_performers(local.id, o, second.id)
        assert {:error, _} = Catalog.branch_performers(local.id, other.org.id, other.branch.id)

        assert {:ok, []} =
                 Catalog.branch_performers(other.owner.id, other.org.id, other.branch.id)

        assert {:ok, []} = Catalog.branch_service_definitions(s.owner.id, o, second.id)

        for kind <- [:service, :performer] do
          assert {:error, _} = Catalog.assignments(local.id, o, kind)
        end
      end)
    end

    {:ok, _} = Identity.revoke_member(s.owner.id, o, local.id)

    for mode <- [[:a], []] do
      RelationRead.during(mode, nil, fn ->
        assert {:error, _} = Catalog.branch_performers(local.id, o, b)
        assert {:error, _} = Catalog.branch_service_definitions(local.id, o, b)
      end)
    end

    for key <- [:location_services, :location_performers] do
      q = %{key: {:catalog, key}, scope: :location}
      assert {:error, _} = RelationDirectory.count(%{}, q, {:location, b})
    end

    for key <- [:service_assignments, :performer_assignments] do
      assert {:ok, question} = Relix.Relations.lookup(RelationDirectory, {:catalog, key})
      type = if key == :service_assignments, do: :service_assignment, else: :performer_assignment
      cmd = %{key: question.key, from: {:company, o}, to: {type, {1, b}}, action: :detach}
      assert {:error, :unsupported_operation} = Relix.Relations.Direct.prepare(question, cmd)
    end
  end
end

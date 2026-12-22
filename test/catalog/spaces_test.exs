defmodule Ritmica.Catalog.SpacesTest do
  use Ritmica.DataCase, async: false

  alias Ritmica.{Audit, Organizations, Spaces}

  test "spaces are created only when requested and stay optional after profile edits" do
    s = provisioned_business("initial-space")
    assert s.branch.active_space_count == 1

    assert {:ok, [%{name: "Основной зал", mode: :exclusive, capacity: nil}]} =
             spaces(s)

    assert {:ok, branch} =
             Organizations.create_branch_for_operator(s.operator.id, s.org.id, %{
               name: "Second",
               time_zone: "Europe/Moscow"
             })

    assert {:ok, []} = spaces(s, branch)

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, branch.id, %{name: "New name"})

    assert {:ok, []} = spaces(s, branch)
  end

  test "a branch and its ordered spaces save together and replay only once" do
    s = provisioned_business("branch-drafts")

    attrs = %{
      "name" => "Three rooms",
      "time_zone" => "Europe/Moscow",
      "creation_key" => "new-branch-editor",
      "spaces" => [
        %{"name" => "First", "draft_key" => "first"},
        %{"name" => "Second", "draft_key" => "second", "mode" => "shared"},
        %{"name" => "Third", "draft_key" => "third"}
      ]
    }

    assert {:error, {:space, 1, changeset}} =
             Organizations.create_branch(s.owner.id, s.org.id, attrs)

    assert changeset.errors[:capacity]
    assert {:ok, [_]} = Organizations.list_branches(s.owner.id, s.org.id)

    attrs =
      put_in(attrs["spaces"], List.update_at(attrs["spaces"], 1, &Map.put(&1, "capacity", "6")))

    assert {:ok, branch} = Organizations.create_branch(s.owner.id, s.org.id, attrs)
    assert {:ok, %{id: same}} = Organizations.create_branch(s.owner.id, s.org.id, attrs)
    assert same == branch.id

    assert {:error, :idempotency_conflict} =
             Organizations.create_branch(s.owner.id, s.org.id, %{
               attrs
               | "name" => "Different request"
             })

    assert {:ok, [_, %{active_space_count: 3}]} =
             Organizations.list_branches(s.owner.id, s.org.id)

    assert {:ok, [first, second, third]} = spaces(s, branch)
    assert %{mode: :shared, capacity: 6, name: "Second"} = second

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, branch.id, %{
               "spaces" => Enum.map([third, first, second], &%{"id" => &1.id})
             })

    assert {:ok, [%{name: "Third"}, %{name: "First"}, %{name: "Second"}]} = spaces(s, branch)
  end

  test "name normalization, branch and role scope, and archive restoration are enforced" do
    s = provisioned_business("space-isolation")
    other = add_branch(s)
    {:ok, [room]} = spaces(s)
    {:ok, [other_room]} = spaces(s, other)

    assert {:error, {:space, 0, changeset}} =
             save(s, [%{"id" => other_room.id, "name" => "Stolen"}])

    assert changeset.errors[:id]

    assert {:error, {:space, 0, changeset}} = save(s, [%{"name" => "  оСНОВНОЙ   ЗАЛ  "}])
    assert changeset.errors[:name]
    assert {:ok, _} = save(s, [%{"id" => room.id, "archived" => true}])
    assert {:ok, []} = spaces(s)
    assert {:ok, _} = save(s, [%{"id" => room.id, "archived" => false}])

    visitor = account("Receptionist")
    grant(s.owner, s.org, visitor, :reception, [other])
    assert {:error, _} = Spaces.list_spaces(visitor.id, s.org.id, s.branch.id)

    assert {:error, :forbidden} =
             Organizations.update_branch(visitor.id, s.org.id, other.id, %{
               "spaces" => [%{"name" => "New"}]
             })

    stranger = provisioned_business("other-space-org")
    assert {:error, :forbidden} = Spaces.list_spaces(stranger.owner.id, s.org.id, other.id)

    assert {:ok, _} = save(s, [%{"id" => room.id, "archived" => true}, %{"name" => room.name}])
    assert {:ok, [new]} = spaces(s)
    assert new.id != room.id

    assert {:error, {:space, 0, changeset}} = save(s, [%{"id" => room.id, "archived" => false}])
    assert changeset.errors[:name]

    assert {:ok, _} = save(s, [%{"id" => room.id, "archived" => false, "name" => "Restored"}])
    assert {:ok, events} = Audit.list_for_organization(s.owner.id, s.org.id)
    assert Enum.any?(events, &(&1.action == "space.restored" and &1.subject_id == room.id))
  end

  test "custom local hours fit the branch and closures are converted to UTC" do
    s = provisioned_business("space-hours")
    {:ok, [room]} = spaces(s)

    hours =
      Map.new(1..7, fn day ->
        {to_string(day), %{"enabled" => "true", "from" => "10:00", "to" => "14:00"}}
      end)

    attrs = %{
      "id" => room.id,
      "hours_mode" => "custom",
      "weekly_hours" => hours,
      "closures" => [
        %{
          "starts_at" => "2026-12-19T10:00",
          "ends_at" => "2026-12-19T13:30",
          "reason" => "Cleaning"
        }
      ]
    }

    assert {:ok, _} = save(s, [attrs])
    assert {:ok, [%{weekly_hours: ^hours, closures: [closure]}]} = spaces(s)
    assert DateTime.compare(closure.starts_at, ~U[2026-12-19 07:00:00Z]) == :eq
    assert DateTime.compare(closure.ends_at, ~U[2026-12-19 10:30:00Z]) == :eq

    assert {:ok, _} = save(s, [attrs])
    assert {:ok, [%{closures: [%{id: same}]}]} = spaces(s)
    assert same == closure.id

    invalid = put_in(attrs["weekly_hours"]["1"]["to"], "21:30")
    assert {:error, {:space, 0, changeset}} = save(s, [invalid])
    assert changeset.errors[:weekly_hours]

    assert {:ok, _} = save(s, [%{"id" => room.id, "closures" => []}])
    assert {:ok, [%{closures: []}]} = spaces(s)
  end

  test "stable draft keys make retries of a new space idempotent on an existing branch" do
    s = provisioned_business("space-idempotent-draft")
    attrs = %{"name" => "New", "draft_key" => "draft-copy"}

    assert {:ok, _} = save(s, [attrs])
    assert {:ok, [_, first]} = spaces(s)
    assert {:ok, _} = save(s, [attrs])
    assert {:ok, [_, second]} = spaces(s)
    assert first.id == second.id
  end

  defp spaces(s), do: spaces(s, s.branch)
  defp spaces(s, branch), do: Spaces.list_spaces(s.owner.id, s.org.id, branch.id)

  defp save(s, rows),
    do: Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{"spaces" => rows})
end

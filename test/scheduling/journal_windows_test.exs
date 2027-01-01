defmodule Ritmica.JournalWindowsTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Bookings, Scheduling}
  alias Ritmica.Scheduling.Windows

  test "all selected performers must be assigned in one authorized location" do
    s = provisioned_studio("windows-common")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    first = performer(s)
    second = performer(s, "Second")
    {:ok, other} = Ritmica.Catalog.create_performer(a, o, %{name: "Unassigned"})
    start = moment(s, ~T[10:00:00])

    row = fn p ->
      %{
        performer_id: p.id,
        starts_at: start,
        ends_at: DateTime.add(start, 60, :minute),
        service_ids: nil,
        kind: :closed
      }
    end

    preview = fn people -> Windows.preview(a, o, b, Enum.map(people, row)) end

    Ritmica.RelationRead.observe(&send(self(), &1), fn ->
      {{:ok, [_, _]}, _, sql} =
        Ritmica.QueryProbe.capture(fn -> preview.([first, second, first]) end, self())

      assert Enum.count(sql, &(Ritmica.QueryProbe.source(&1) == "performer_branches")) == 1

      assert_received %{
        key: {:catalog, :window_location},
        action: :search_set,
        inputs: 2,
        items: 1
      }

      assert {:error, :invalid_selection} = preview.([first, other])
      assert_received %{key: {:catalog, :window_location}, items: 0}
    end)

    request = %{
      sources: [performer: first.id],
      targets: [location: b],
      mode: :all,
      result: :complete
    }

    assert {:error, :forbidden} =
             Relix.Relations.Search.run(
               Ritmica.Catalog.RelationDirectory,
               %{actor: a, company: o},
               {:catalog, :window_location},
               request
             )

    assert {:error, :invalid_selection} = preview.([first, performer(studio("other-company"))])

    {:ok, review} = Ritmica.Catalog.preview_assignments(a, o, :performer, second.id, [], :any)

    {:ok, _} =
      Ritmica.Catalog.replace_assignments(a, o, :performer, second.id, [], :any, review.token)

    assert {:error, :invalid_selection} = preview.([first, second])
    assert {:ok, [_]} = preview.([first])

    for sources <- [[], List.duplicate({:performer, first.id}, 105)] do
      assert {:error, reason} =
               Relix.Relations.Search.run(
                 Ritmica.Catalog.RelationDirectory,
                 make_ref(),
                 {:catalog, :window_location},
                 %{request | sources: sources}
               )

      assert reason == if(sources == [], do: :forbidden, else: :invalid_input)
    end
  end

  test "linked reservation scopes are checked in one query including the last location" do
    s = studio("linked-locations")
    other = add_branch(s)
    admin = account()
    grant(s.owner, s.org, admin, :admin, [s.branch])

    check = fn actor, ids ->
      Ritmica.Access.run(actor.id, s.org.id, :member, fn member ->
        plan = %{linked: Enum.map(ids, &{1, &1})}
        {:ok, Ritmica.ShiftCancellations.Preview.allowed(member, plan)}
      end)
    end

    ids = [s.branch.id, s.branch.id, other.id]
    {{:ok, :ok}, _, sql} = Ritmica.QueryProbe.capture(fn -> check.(s.owner, ids) end, self())
    assert Enum.count(sql, &(Ritmica.QueryProbe.source(&1) == "branches")) == 1
    assert {:ok, :ok} = check.(admin, [])
    assert {:ok, :ok} = check.(admin, [s.branch.id])
    assert {:ok, {:error, :cross_branch_reservation}} = check.(admin, ids)
    assert {:ok, {:error, :cross_branch_reservation}} = check.(s.owner, ids ++ [nil])
    {:ok, _} = Ritmica.Identity.revoke_member(s.owner.id, s.org.id, admin.id)
    assert {:error, _} = check.(admin, [s.branch.id])
  end

  test "journal uses the active form only in the authorized company" do
    alias Ritmica.Publication.Journal
    s = studio("journal-public-form")
    other = studio("journal-foreign-form")
    person = performer(s)
    shift(s, person)
    public!(s)
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id
    start = moment(s, ~T[10:00:00])
    assert {:ok, []} = Journal.window_forms(actor, org, branch)
    assert {:ok, _} = Ritmica.Publication.save_draft(actor, org, %{"branch_ids" => [branch]})
    assert {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)
    assert {:ok, [{_, form}]} = Journal.window_forms(actor, org, branch)
    assert {:error, _} = Journal.window_forms(other.owner.id, org, branch)
    dates = Date.range(s.day, s.day)

    assert {:ok, slots} =
             Journal.window_slots(actor, org, branch, s.service.id, [person.id], dates, form)

    assert Enum.any?(slots, &(&1.starts_at == start))

    assert {:ok, []} =
             Journal.window_slots(actor, org, branch, s.service.id, [person.id], dates, -1)

    assert {:ok, :unpublished} =
             Journal.explain_window(actor, org, branch, person.id, s.service.id, start, -1)

    assert {:ok, :available} =
             Journal.explain_window(actor, org, branch, person.id, s.service.id, start, form)
  end

  for storage <- [:legacy, :studio] do
    @storage storage
    test "exact window picks one start, survives replay, and disappears on removal in #{storage}" do
      s = if @storage == :studio, do: provisioned_studio("windows-schema"), else: studio()
      person = performer(s)
      public!(s)
      actor = s.owner.id
      org = s.org.id
      branch = s.branch.id
      start = moment(s, ~T[10:00:00])

      assert {:ok, :registered} =
               Scheduling.Projection.register_day(org, branch, person.id, s.day)

      day =
        Repo.get_by!(
          Scheduling.Projection,
          [organization_id: org, performer_id: person.id, day: s.day],
          prefix: Ecto.get_meta(s.branch, :prefix)
        )

      row = %{
        performer_id: person.id,
        kind: :exact,
        service_ids: [s.service.id],
        session_start: start,
        starts_at: DateTime.add(start, -15, :minute),
        ends_at: DateTime.add(start, 45, :minute)
      }

      assert {:ok, [%{conflict: nil}] = plan} = Windows.preview(actor, org, branch, [row])
      assert {:ok, [id]} = Windows.apply(actor, org, branch, [row], plan, "exact")
      assert {:ok, [^id]} = Windows.apply(actor, org, branch, [row], plan, "exact")
      assert Repo.reload!(day).revision == day.revision + 1

      assert {:ok, %{slots: [%{starts_at: ^start}]}} =
               Scheduling.public_availability(s.org.slug, branch, s.service.id, s.day)

      assert {:ok, ^id} = Windows.remove(actor, org, branch, id, 1)
      assert Repo.reload!(day).revision == day.revision + 2

      assert {:ok, %{slots: []}} =
               Scheduling.public_availability(s.org.slug, branch, s.service.id, s.day)
    end
  end

  test "group windows check the entire batch and allow fixing one space before applying" do
    s = provisioned_studio("window-group-space")
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id

    assert {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, org, [:group_classes])

    assert {:ok, service} =
             Ritmica.Catalog.create_service(actor, org, %{
               name: "Group class",
               category_id: s.service.category_id,
               service_type: "group",
               duration_minutes: 30,
               capacity: 4
             })

    s = %{s | service: service}
    first = performer(s, "First trainer")
    second = performer(s, "Second trainer")
    shift(s, first)
    shift(s, second)
    assert {:ok, [default]} = Ritmica.Spaces.list_spaces(actor, org, branch)

    assert {:ok, _} =
             Ritmica.Organizations.update_branch(actor, org, branch, %{
               spaces: [%{id: default.id}, %{name: "Второй зал"}]
             })

    assert {:ok, [_, alternate]} = Ritmica.Spaces.list_spaces(actor, org, branch)
    start = moment(s, ~T[10:00:00])

    rows =
      for person <- [first, second] do
        %{
          kind: :group,
          performer_id: person.id,
          service_ids: [service.id],
          session_start: start,
          starts_at: start,
          ends_at: DateTime.add(start, 30, :minute),
          space_id: default.id
        }
      end

    assert {:ok, [%{conflict: nil}, %{conflict: {:space, _}}] = plan} =
             Windows.preview(actor, org, branch, rows)

    assert {:error, {:review, _}} = Windows.apply(actor, org, branch, rows, plan, "conflict")

    [left, right] = rows
    corrected = [left, %{right | space_id: alternate.id}]

    assert {:ok, [%{conflict: nil}, %{conflict: nil}] = plan} =
             Windows.preview(actor, org, branch, corrected)

    assert {:ok, [_, _] = ids} = Windows.apply(actor, org, branch, corrected, plan, "resolved")
    assert {:ok, ^ids} = Windows.apply(actor, org, branch, corrected, plan, "resolved")
  end

  test "booking after preview rejects the entire closure batch" do
    s = studio()
    p = performer(s)
    shift(s, p)
    public!(s)

    rows =
      for time <- [~T[09:00:00], ~T[14:00:00]] do
        left = moment(s, time)

        %{
          kind: :closed,
          performer_id: p.id,
          service_ids: nil,
          starts_at: left,
          ends_at: DateTime.add(left, 60, :minute)
        }
      end

    assert {:ok, plan} = Windows.preview(s.owner.id, s.org.id, s.branch.id, rows)

    assert {:ok, [_]} =
             Bookings.public_book(
               s.org.slug,
               "after-preview",
               %{name: "Guest", phone: "+79991234568"},
               [selection(s, moment(s, ~T[14:15:00]), p)]
             )

    assert {:error, {:review, [%{conflict: nil}, %{conflict: :occupied}]}} =
             Windows.apply(s.owner.id, s.org.id, s.branch.id, rows, plan, "close")

    assert {:ok, []} =
             Windows.list(s.owner.id, s.org.id, s.branch.id, Date.range(s.day, s.day), [p.id])
  end

  test "replacing the center of a manual interval preserves both ends and its service restriction" do
    s = studio()
    p = performer(s)
    args = [s.owner.id, s.org.id, s.branch.id]

    original = %{
      kind: :open,
      performer_id: p.id,
      starts_at: moment(s, ~T[09:00:00]),
      ends_at: moment(s, ~T[12:00:00]),
      service_ids: [s.service.id]
    }

    commit = fn row, key ->
      assert {:ok, [%{conflict: nil}] = preview} = apply(Windows, :preview, args ++ [[row]])
      assert {:ok, [_]} = apply(Windows, :apply, args ++ [[row], preview, key])
    end

    commit.(original, "original")

    closure = %{
      original
      | kind: :closed,
        starts_at: moment(s, ~T[10:00:00]),
        ends_at: moment(s, ~T[11:00:00]),
        service_ids: nil
    }

    assert {:ok, [%{conflict: :overlap}]} = apply(Windows, :preview, args ++ [[closure]])
    commit.(Map.put(closure, :replace, true), "replace")

    assert {:ok, [first, middle, last]} =
             Windows.list(s.owner.id, s.org.id, s.branch.id, Date.range(s.day, s.day), [p.id])

    assert {first.starts_at, first.ends_at, first.service_ids} ==
             {original.starts_at, closure.starts_at, original.service_ids}

    assert middle.kind == :closed

    assert {last.starts_at, last.ends_at, last.service_ids} ==
             {closure.ends_at, original.ends_at, original.service_ids}
  end

  test "performer edit is opt-in and restricted to the performer's own individual windows" do
    s = studio()
    person = performer(s)
    peer = performer(s, "Peer")

    {:ok, member} =
      Ritmica.Identity.create_staff(
        s.owner.id,
        s.org.id,
        "windows-master@example.test",
        "Master",
        :performer,
        [s.branch.id],
        "local fixture password",
        performer_id: person.id
      )

    row = %{
      kind: :open,
      performer_id: person.id,
      starts_at: moment(s, ~T[10:00:00]),
      ends_at: moment(s, ~T[11:00:00]),
      service_ids: nil
    }

    preview = fn item -> Windows.preview(member.account_id, s.org.id, s.branch.id, [item]) end
    assert {:error, _} = preview.(row)

    assert {:ok, :performer} =
             Ritmica.Identity.update_role(
               s.org.created_by_id,
               s.org.id,
               :performer,
               %{"edit_own_windows" => true},
               :any
             )

    assert {:ok, [%{conflict: nil}] = plan} = preview.(row)

    assert {:ok, [_]} =
             Windows.apply(member.account_id, s.org.id, s.branch.id, [row], plan, "own-window")

    assert {:error, _} = preview.(%{row | performer_id: peer.id})

    assert {:error, _} =
             preview.(
               Map.merge(row, %{
                 kind: :group,
                 session_start: row.starts_at,
                 service_ids: [s.service.id]
               })
             )
  end
end

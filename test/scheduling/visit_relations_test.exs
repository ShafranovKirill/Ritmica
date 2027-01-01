defmodule Ritmica.VisitRelationsTest do
  use Ritmica.DataCase, async: false
  alias Ritmica.{CalendarFeed, Publication, ReadProfile, RelationRead}
  alias Ritmica.Scheduling.Journal
  @old [:a, :s, :p, :c, :d]
  @variants [@old, [:v], @old ++ [:v], @old]

  test "editor, staff and bearer read the same facts and revoke stays final" do
    s = ReadProfile.managed(:pro, "visit-contract")
    ReadProfile.publish(s)
    first = ReadProfile.populate(s, 1..1)
    actor = s.owner.id
    org = s.org.id
    stranger = Ritmica.TestFixtures.account()
    {:ok, url} = CalendarFeed.issue(actor, org)
    token = Path.basename(url, ".ics")

    results =
      for groups <- @variants do
        RelationRead.during(groups, nil, fn ->
          assert {:error, _} = Publication.preview(stranger.id, org)
          assert {:error, _} = Journal.list(stranger.id, org, s.branch.id, s.day, :day)
          assert {:ok, [card]} = Journal.list(actor, org, s.branch.id, s.day, :day)
          assert card.booking.id == first.id
          assert {:ok, calendar} = CalendarFeed.render(token)
          assert calendar =~ "BEGIN:VEVENT"
          assert {:ok, forms} = Publication.list_forms(actor, org)
          assert {:ok, links} = Publication.published_links(actor, org)
          {card, forms, links, calendar}
        end)
      end

    assert length(Enum.uniq(results)) == 1
    RelationRead.during([:v], nil, fn -> assert {:ok, _} = CalendarFeed.revoke(actor, org) end)

    for groups <- @variants do
      assert {:error, :not_found} =
               RelationRead.during(groups, nil, fn -> CalendarFeed.render(token) end)
    end
  end

  test "private projections reject invented access and retain every page and empty group" do
    for provider <- [
          Ritmica.Publication.Relations,
          Ritmica.Public.Relations,
          Ritmica.VisitData.Relations,
          Ritmica.Visits.Relations
        ] do
      assert {:error, :forbidden} = provider.read(%{}, %{})
    end

    assert {:error, :forbidden} = Ritmica.Visits.Relations.load_set(%{}, %{})

    RelationRead.during([:v], fn event -> send(self(), {:observed, event.key}) end, fn ->
      rows = for id <- 1..201, do: %{id: id}
      assert ^rows = Ritmica.Visits.Relations.rows(rows, :waiting, {:location, 1}, :wait_entry)
      for _ <- 1..3, do: assert_received({:observed, {:visits, :waiting}})

      assert :ok =
               Ritmica.Visits.Relations.dependencies(
                 :locked_sessions,
                 [{:series, 1}, {:series, 2}],
                 :session,
                 fn
                   1 -> []
                   2 -> Enum.to_list(1..2001)
                 end
               )

      assert {:error, :invalid_reply} =
               RelationRead.projected_rows(
                 Ritmica.Visits.RelationDirectory,
                 {:visits, :waiting},
                 {:location, 1},
                 :wait_entry,
                 rows ++ [hd(rows)],
                 & &1.id
               )
    end)
  end
end

defmodule Ritmica.VisitEffectsTest do
  use ExUnit.Case, async: false
  import Ritmica.SchedulingFixtures
  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.{Bookings, RelationRead, Repo}
  alias Ritmica.Scheduling.Journal

  @old [:a, :s, :p, :c, :d]

  test "independent booking, replay and collision keep statements, locks and one event" do
    handler = make_ref()
    :ok = :telemetry.attach(handler, [:ritmica, :repo, :query], &__MODULE__.observe/4, self())
    on_exit(fn -> :telemetry.detach(handler) end)

    results =
      for groups <- [@old, [:v], @old ++ [:v], @old] do
        :ok = Sandbox.checkout(Repo)

        try do
          s = provisioned_studio("visit-effects")
          person = performer(s)
          shift(s, person)
          request = selection(s, moment(s, ~T[10:00:00]), person)
          book = fn key -> Bookings.book(s.owner.id, s.org.id, key, s.customer.id, [request]) end

          RelationRead.during(groups, nil, fn ->
            Process.put(:visit_sql, [])
            assert {:ok, [id]} = book.("visit")
            assert {:ok, [^id]} = book.("visit")
            assert {:error, {:unavailable, [_]}} = book.("other")
            statements = Process.delete(:visit_sql)
            assert Enum.any?(statements, &String.contains?(&1, "FOR SHARE"))

            assert {:ok, [%{kind: :confirmed}]} =
                     Journal.booking_history(s.owner.id, s.org.id, id)

            assert {:ok, [%{booking: %{id: ^id}}]} =
                     Journal.list(s.owner.id, s.org.id, s.branch.id, s.day, :day)

            Enum.map(statements, &String.replace(&1, ~r/org_[0-9]+/, "org_fixture"))
          end)
        after
          :ok = Sandbox.checkin(Repo)
        end
      end

    assert length(Enum.uniq(results)) == 1
  end

  def observe(_, _, %{query: query}, pid) when pid == self() do
    if sql = Process.get(:visit_sql), do: Process.put(:visit_sql, [query | sql])
  end

  def observe(_, _, _, _), do: :ok
end

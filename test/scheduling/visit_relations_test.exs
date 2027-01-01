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

    results = for groups <- @variants do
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
      assert {:error, :not_found} = RelationRead.during(groups, nil, fn -> CalendarFeed.render(token) end)
    end
  end

  test "private projections reject invented access and retain every page and empty group" do
    for provider <- [Ritmica.Publication.Relations, Ritmica.Public.Relations, Ritmica.VisitData.Relations, Ritmica.Visits.Relations] do
      assert {:error, :forbidden} = provider.read(%{}, %{})
    end
    assert {:error, :forbidden} = Ritmica.Visits.Relations.load_set(%{}, %{})
    RelationRead.during([:v], fn event -> send(self(), {:observed, event.key}) end, fn ->
      rows = for id <- 1..201, do: %{id: id}
      assert ^rows = Ritmica.Visits.Relations.rows(rows, :waiting, {:location, 1}, :wait_entry)
      for _ <- 1..3, do: assert_received({:observed, {:visits, :waiting}})
      assert :ok = Ritmica.Visits.Relations.dependencies(:locked_sessions, [{:series,1},{:series,2}], :session, fn
        1 -> []
        2 -> Enum.to_list(1..2001)
      end)
      assert {:error, :invalid_reply} = RelationRead.visit_references(Ritmica.Visits.RelationDirectory, {:visits,:waiting}, {:location,1}, :wait_entry, rows ++ [hd(rows)])
    end)
  end
end

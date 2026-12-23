defmodule Ritmica.IndividualBookingTest do
  use Ritmica.DataCase, async: true

  import Phoenix.ConnTest
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures, only: [add_branch: 2, publish_site: 3]

  alias Ritmica.{Catalog, Publication, Repo}
  alias Ritmica.Publication.IndividualScenario
  alias Ritmica.Scheduling.{Booking, Calendar}

  @endpoint RitmicaWeb.Endpoint

  setup do
    s = studio("individual-builder")
    public!(s)
    {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)

    anna = performer(s, "Анна")
    ira = performer(s, "Ира")
    other_branch = add_branch(s, "Сокол")
    offer(s, ira, other_branch)
    shift(s, anna, %{weekday: nil, day: s.day, starts_at: ~T[09:45:00], ends_at: ~T[10:45:00]})
    shift(s, ira, %{weekday: nil, day: s.day, starts_at: ~T[09:45:00], ends_at: ~T[10:45:00]})
    shift(s, ira, %{}, other_branch)

    {:ok, wellness} = Catalog.create_category(s.owner.id, s.org.id, %{name: "Wellness"})

    {:ok, longer} =
      Catalog.create_service(s.owner.id, s.org.id, %{
        name: "Длинное занятие",
        category_id: wellness.id,
        duration_minutes: 60
      })

    offer(%{s | service: longer}, anna, s.branch)

    {:ok, page} =
      Publication.create_form(s.owner.id, s.org.id, %{
        "name" => "Сценарии",
        "slug" => "scenarios",
        "type" => "custom",
        "branch_ids" => [s.branch.id, other_branch.id]
      })

    %{
      s: s,
      anna: anna,
      ira: ira,
      branch: other_branch,
      longer: longer,
      page: page,
      path: "/public/#{s.org.slug}/f/scenarios",
      params: %{
        branch_id: s.branch.id,
        week_start: s.day,
        date: s.day
      }
    }
  end

  test "an uncategorized service appears in the public booking catalog", %{s: s} do
    {:ok, service} =
      Catalog.create_service(s.owner.id, s.org.id, %{name: "Консультация", duration_minutes: 30})

    person = performer(%{s | service: service}, "Консультант")
    assert {:ok, catalog} = Catalog.public_catalog(s.org.slug)
    compact = Ritmica.Catalog.PublicOffers.compact_catalog(catalog)

    assert Enum.any?(compact.offers, fn [branch, category, item, staff | _] ->
             branch == s.branch.id and is_nil(category) and item == service.id and
               staff == person.id
           end)

    assert Enum.all?(compact.categories, & &1.id)
  end

  test "published day and preview apply any exclusions but preserve direct selection", c do
    deploy(c, %{"excluded_any_by_branch" => %{to_string(c.s.branch.id) => [c.ira.id]}})
    s = c.s
    ref = {s.org.slug, {:slug, "scenarios"}, nil}

    params = %{
      "branch_id" => s.branch.id,
      "service_id" => s.service.id,
      "date" => Date.to_iso8601(s.day)
    }

    assert {:ok, %{slots: slots, sessions: []}} = Ritmica.PublicBooking.availability(ref, params)

    assert Enum.uniq(Enum.map(slots, & &1.performer_id)) == [c.anna.id]
    direct = Map.put(params, "performer_id", c.ira.id)
    assert {:ok, %{slots: [ira]}} = Ritmica.PublicBooking.availability(ref, direct)
    assert ira.performer_id == c.ira.id
    {:ok, content} = Publication.with_form(ref, fn _, _, content -> {:ok, content} end)

    for query <- [params, direct, Map.put(params, "performer_id", "any")] do
      assert Ritmica.PublicBooking.preview_availability(s.org.id, content, query) ==
               Ritmica.PublicBooking.availability(ref, query)
    end

    assert {:ok, %{slots: filtered}} =
             Ritmica.PublicBooking.availability(ref, Map.put(params, "performer_id", "any"))

    assert filtered == slots

    assert %{"slots" => json, "sessions" => []} =
             read(c, service_id: s.service.id, performer_id: "any")

    assert Enum.map(json, & &1["performer_id"]) == Enum.map(filtered, & &1.performer_id)

    assert {:ok, %{slots: [], sessions: []}} =
             Ritmica.PublicBooking.availability(ref, %{params | "date" => "2000-01-01"})

    assert {:error, :invalid_selection} =
             Ritmica.PublicBooking.availability(ref, %{params | "date" => "bad"})

    assert {:error, :not_found} =
             Ritmica.PublicBooking.availability(ref, %{params | "branch_id" => 999_999_999})

    assert {:ok, %{slots: unfiltered, sessions: []}} =
             Ritmica.Scheduling.public_availability(
               s.org.slug,
               s.branch.id,
               s.service.id,
               s.day,
               :any,
               :public
             )

    assert unfiltered == slots ++ [ira]

    assert {:error, :not_found} =
             Ritmica.Scheduling.public_availability(s.org.slug, 999_999_999, s.service.id, s.day)
  end

  test "next searches one bounded period with the same exclusions and explicit selection", c do
    deploy(c, %{"excluded_any_by_branch" => %{to_string(c.s.branch.id) => [c.ira.id]}})
    params = [search: "next", date: Date.add(c.s.day, -1), service_id: c.s.service.id]
    assert %{"date" => date, "slots" => [slot]} = read(c, params)
    assert date == Date.to_iso8601(c.s.day)
    assert slot["performer_id"] == c.anna.id

    assert %{"date" => ^date, "starts" => [%{"options" => [^slot], "choice_required" => false}]} =
             read(c, params ++ [view: "starts"])

    assert read(c, params ++ [performer_id: "any"])["slots"] == [slot]
    assert %{"slots" => [direct]} = read(c, params ++ [performer_id: c.ira.id])
    assert direct["performer_id"] == c.ira.id

    assert %{"date" => nil, "slots" => [], "continue_after" => nil} =
             read(c, params ++ [date: Date.add(c.s.day, 400)])

    assert %{"date" => nil, "slots" => [], "continue_after" => cursor} =
             read(c, params ++ [date: c.s.day])

    assert cursor == Date.to_iso8601(Date.add(c.s.day, 14))

    # No projection worker runs between the empty response and this change.
    next = Date.add(c.s.day, 3)
    shift(c.s, c.anna, %{weekday: nil, day: next, starts_at: ~T[09:45:00], ends_at: ~T[10:45:00]})

    shift(c.s, c.anna, %{
      weekday: nil,
      day: Date.add(next, 1),
      starts_at: ~T[09:45:00],
      ends_at: ~T[10:45:00]
    })

    assert %{"date" => found, "slots" => [fresh]} = read(c, params ++ [date: c.s.day])
    assert found == Date.to_iso8601(next)
    assert fresh["performer_id"] == c.anna.id
    assert %{"slots" => []} = read(c, params ++ [date: c.s.day, performer_id: c.ira.id])
  end

  test "time before service uses real starts, exact viable pairs and the final quoted terms", c do
    live =
      deploy(c, %{
        "format" => "steps",
        "order" => ~w(time service performer),
        "excluded_any_by_branch" => %{to_string(c.s.branch.id) => [c.ira.id]}
      })

    data = read(c, view: "week")
    assert hd(data["days"])["available"]
    assert Enum.find(data["times"], &(&1["starts_at"] == starts(c)))["count"] == 1

    assert %{"form_version" => version, "options" => options} =
             read(c, view: "matches", starts_at: starts(c))

    assert version == live.version

    assert options == [
             %{"performer_id" => c.anna.id, "service_id" => c.s.service.id}
           ]

    assert %{"options" => []} =
             read(c, view: "time", service_id: c.longer.id, starts_at: starts(c))

    assert %{"options" => [any]} =
             read(c, view: "time", performer_id: "any", starts_at: starts(c))

    assert any["performer_id"] == c.anna.id

    assert %{"options" => [explicit]} =
             read(c, view: "time", performer_id: c.ira.id, starts_at: starts(c))

    assert explicit["performer_id"] == c.ira.id
    assert {:ok, [id]} = confirm(c, c.path, any, "published-individual")
    assert {:ok, [^id]} = confirm(c, c.path, any, "published-individual")

    visit = Repo.get!(Booking, id)
    assert visit.status == :confirmed
    assert visit.performer_id == c.anna.id
    assert visit.terms["booking_form"] == %{"form_id" => c.page.id, "version_id" => live.version}
  end

  test "one restricted publication retains its links, widget and theme across switch and return",
       c do
    org = c.s.org.id
    actor = c.s.operator.id
    id = c.page.id
    origin = "https://partner.example.test"

    link = %{
      "mode" => "fixed",
      "branch_id" => c.s.branch.id,
      "service_id" => c.s.service.id,
      "performer_id" => c.anna.id
    }

    attrs = %{
      "branch_ids" => [c.s.branch.id],
      "origins" => [origin],
      "theme" => %{"button_color" => "#123456", "phone" => "+79990001122"},
      "individual" => Map.put(IndividualScenario.defaults(), "links", %{"anna" => link})
    }

    {:ok, _} = Publication.save_draft(c.s.owner.id, org, id, attrs, 1)
    {:ok, _} = Publication.mark_ready(c.s.owner.id, org, id, 2, nil)
    {:ok, live} = Publication.publish(actor, org, id, 2, "restricted")
    {:ok, plan} = Publication.plan_legacy_transition(actor, org)
    path = c.path <> "/l/anna"

    check = fn ->
      data =
        form(
          path <>
            "?performer_id=#{c.ira.id}&mode=inline&embed_origin=#{URI.encode_www_form(origin)}&utm_source=partner"
        )

      assert data["locked"]["performer_id"] == c.anna.id
      assert data["content"]["theme"]["button_color"] == "#123456"
      assert data["content"]["theme"]["phone"] == "+79990001122"
      refute data["content"]["theme"]["gradient_color"]
      assert [offer] = data["catalog"]["offerings"]
      assert offer["performer"]["id"] == c.anna.id
      assert get(build_conn(), c.path <> "/l/unknown").status == 404
    end

    check.()
    {:ok, switched} = Publication.switch_booking_page(actor, org, id, plan.fingerprint)
    check.()
    assert {:ok, forms} = Publication.list_forms(c.s.owner.id, org)
    refute Enum.any?(forms, & &1.converted_workspace)

    {:ok, updated} =
      Publication.save_draft(
        c.s.owner.id,
        org,
        id,
        %{"theme" => Map.put(attrs["theme"], "name", "New")},
        2
      )

    {:ok, _} = Publication.mark_ready(c.s.owner.id, org, id, updated.revision, nil)

    {:ok, released} =
      Publication.publish(actor, org, id, updated.revision, "new-name", switched.version)

    assert form(path)["content"]["booking_page"]
    check.()
    {:ok, _} = Publication.rollback(actor, org, id, live.version, released.version)
    check.()
  end

  test "the links route keeps constraints across HTML, looks ups and bookings", c do
    deploy(c, %{
      "category_ids" => [c.s.service.category_id],
      "links" => %{
        "only-anna" => %{
          "mode" => "fixed",
          "branch_id" => c.s.branch.id,
          "performer_id" => c.anna.id,
          "service_id" => c.s.service.id
        },
        "try-ira" => %{"mode" => "suggest", "performer_id" => c.ira.id}
      }
    })

    restricted = c.path <> "/l/only-anna"

    assert %{"locked" => %{"performer_id" => person}, "catalog" => %{"offerings" => [row]}} =
             form(restricted)

    assert person == c.anna.id
    refute Map.has_key?(form(restricted)["content"]["individual"], "links")
    assert row["performer"]["id"] == person

    assert form(restricted <> "?performer_id=#{c.ira.id}")["preselection"]["performer_id"] ==
             person

    assert form(c.path <> "/l/try-ira")["preselection"]["performer_id"] == c.ira.id
    assert length(form(c.path <> "/l/try-ira")["catalog"]["offerings"]) == 3

    assert %{"options" => []} =
             read(%{c | path: restricted},
               view: "time",
               performer_id: c.ira.id,
               starts_at: starts(c)
             )

    assert %{"options" => [ira]} =
             read(c, view: "time", performer_id: c.ira.id, starts_at: starts(c))

    assert {:error, 404} = confirm(c, restricted, ira, "outside-link")
    assert Repo.aggregate(Booking, :count) == 0
    assert get(build_conn(), c.path <> "/l/unknown") |> response(404)
  end

  test "scenario settings survive type changes and stay versioned", c do
    live =
      deploy(c, %{
        "format" => "steps",
        "order" => ~w(performer time service),
        "labels" => Map.put(IndividualScenario.labels(), "performer", "Тренер")
      })

    # A missing fixed selection remains editable and fails the release check.
    {:ok, previous} = Publication.preview(c.s.owner.id, c.s.org.id, c.page.id)
    current = previous.content["individual"]
    invalid = Map.put(current, "service_mode", "fixed")

    assert {:ok, %{revision: 3}} =
             Publication.save_draft(
               c.s.owner.id,
               c.s.org.id,
               c.page.id,
               %{"individual" => invalid},
               2
             )

    assert {:error, :invalid_individual_selection} =
             Publication.mark_ready(c.s.owner.id, c.s.org.id, c.page.id, 3, nil)

    assert {:error, :invalid_publication} =
             Publication.save_draft(
               c.s.owner.id,
               c.s.org.id,
               c.page.id,
               %{"individual" => Map.put(current, "order", ~w(time time service))},
               3
             )

    assert {:ok, %{revision: 4}} =
             Publication.save_draft(
               c.s.owner.id,
               c.s.org.id,
               c.page.id,
               %{"form_type" => "classic", "individual" => current},
               3
             )

    assert form(c.path)["version"] == live.version

    assert {:ok, %{content: %{"individual" => ^current}}} =
             Publication.save_draft(
               c.s.owner.id,
               c.s.org.id,
               c.page.id,
               %{"form_type" => "custom"},
               4
             )

    assert {:ok, %{revision: 6}} =
             Publication.save_draft(
               c.s.owner.id,
               c.s.org.id,
               c.page.id,
               %{"form_type" => "classic"},
               5
             )

    {:ok, _} = Publication.mark_ready(c.s.owner.id, c.s.org.id, c.page.id, 6, nil)
    {:ok, _} = Publication.publish(c.s.operator.id, c.s.org.id, c.page.id, 6, "classic")
    assert form(c.path)["form_type"] == "classic"
    {:ok, _} = Publication.rollback(c.s.operator.id, c.s.org.id, c.page.id, live.version)
    assert form(c.path)["content"]["individual"]["labels"] == current["labels"]
  end

  test "nearby shows the first three real local starts and honors format and service", c do
    today = Calendar.local_date(DateTime.utc_now(), c.s.branch)
    next_day = Date.add(today, 1)

    shift(c.s, c.anna, %{
      weekday: nil,
      day: next_day,
      starts_at: ~T[10:00:00],
      ends_at: ~T[12:00:00]
    })

    deploy(c, %{"format" => "menu"})
    data = read(c, view: "nearby", service_id: c.s.service.id)

    assert data[to_string(c.anna.id)] ==
             Enum.map([~T[10:15:00], ~T[10:30:00], ~T[10:45:00]], fn time ->
               DateTime.to_iso8601(moment(c.s, time, next_day))
             end)

    assert data[to_string(c.ira.id)] == []
  end

  defp deploy(c, settings) do
    scenario = Map.merge(IndividualScenario.defaults(), settings)

    {:ok, %{revision: revision}} =
      Publication.save_draft(c.s.owner.id, c.s.org.id, c.page.id, %{"individual" => scenario}, 1)

    {:ok, _} = Publication.mark_ready(c.s.owner.id, c.s.org.id, c.page.id, revision, nil)

    {:ok, live} =
      Publication.publish(c.s.operator.id, c.s.org.id, c.page.id, revision, "individual")

    live
  end

  defp form(path), do: get(build_conn(), path) |> json_response(200) |> Map.fetch!("data")

  defp read(c, options) do
    query = URI.encode_query(Map.merge(c.params, Map.new(options)))

    get(build_conn(), c.path <> "/availability?" <> query)
    |> json_response(200)
    |> Map.fetch!("data")
  end

  defp starts(c), do: DateTime.to_iso8601(moment(c.s, ~T[10:00:00]))

  defp confirm(c, path, offer, key) do
    request = Map.take(offer, ~w(service_id performer_id starts_at offer_token))

    conn =
      build_conn()
      |> Plug.Conn.put_req_header("idempotency-key", key)
      |> post(path <> "/bookings", %{
        "name" => "Браузер",
        "phone" => "+79995550001",
        "requests" => [Map.put(request, "branch_id", c.s.branch.id)]
      })

    case conn.status do
      200 -> {:ok, json_response(conn, 200)["data"]}
      status -> {:error, status}
    end
  end
end

defmodule Ritmica.LegacyBookingTransitionTest do
  use Ritmica.DataCase, async: false

  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3, get_resp_header: 2]
  import Ritmica.SchedulingFixtures

  alias Ritmica.{ClientLogin, OrganizationStorage, Organizations, Publication, SiteAddresses}
  alias Ritmica.Publication.{ConditionalPaths, IndividualScenario, LegacyTransition, PublicCache}
  alias Ritmica.Scheduling.Booking

  @endpoint RitmicaWeb.Endpoint
  @origin "https://booking-partner.example.test"
  @phone "+79992220304"

  defmodule Login do
    def configured?(_, method), do: method == :call
    def start(:call, _, _, _, _), do: {:ok, %{}, %{action: "call", numbers: ["+78005550100"]}}
    def verify(:call, _, _, _), do: {:ok, :confirmed}
  end

  setup do
    previous = Application.get_env(:ritmica, :client_login_adapter)
    Application.put_env(:ritmica, :client_login_adapter, Login)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :client_login_adapter, previous),
        else: Application.delete_env(:ritmica, :client_login_adapter)
    end)

    :ok
  end

  test "two studios keep independent branch scopes, visits, historical URLs and repeat after transition" do
    first = fixture("transition-first")
    second = fixture("transition-second")
    assert first.s.branch.id == second.s.branch.id and first.b.id == second.b.id

    first_a = branch_path(first.s, first.s.branch)
    first_b = branch_path(first.s, first.b)
    second_a = branch_path(second.s, second.s.branch)
    second_b = branch_path(second.s, second.b)
    before_a = availability(first.s, first_a, first.s.branch, first.a_person)
    before_b = availability(first.s, first_b, first.b, first.b_person)
    assert before_a["slots"] != [] and before_b["slots"] != []

    token = login(first.s, first.b)
    selection = request(first.s, first.b, first.b_person, ~T[10:00:00])

    assert %{"data" => [visit]} =
             book(first.s, first_b, "old-client", selection, token) |> json_response(200)

    assert [old_visit] = booking_rows(first.s)
    assert old_visit.id == visit

    {:ok, plan} = Publication.plan_legacy_transition(first.s.operator.id, first.s.org.id)

    assert [
             %{
               source_type: "legacy",
               target_type: "classic",
               blockers: [],
               preselection: {:ok, raw}
             }
           ] = plan.forms

    [entry] = plan.forms

    assert Enum.map(entry.page_drafts, & &1.content["branch_ids"]) == [
             [first.s.branch.id],
             [first.b.id]
           ]

    assert {:error, {:blocked, reasons}} =
             Publication.switch_booking_page(
               first.s.operator.id,
               first.s.org.id,
               entry.id,
               plan.fingerprint
             )

    assert :choose_location in reasons
    assert form(first.s, "/form")["version"] == first.version
    assert raw == %{"service_id" => first.s.service.id, "performer_id" => first.a_person.id}

    {:ok, draft} =
      Publication.save_draft(first.s.owner.id, first.s.org.id, %{
        "theme" => %{"name" => "Draft only"}
      })

    assert {:error, {:stale_transition, _}} =
             Publication.transition_legacy(first.s.operator.id, first.s.org.id, plan.fingerprint)

    assert {:ok, %{before: source, after: migrated, id: page_id}} = transition(first.s)
    assert source == first.version
    assert {:ok, current} = Publication.preview(first.s.owner.id, first.s.org.id, page_id)
    assert current.version_id == migrated
    assert current.content == draft.content
    assert current.revision == draft.revision

    assert {:error, :legacy_draft_needs_conversion} =
             Publication.mark_ready(
               first.s.owner.id,
               first.s.org.id,
               page_id,
               draft.revision,
               nil
             )

    assert {:ok, []} =
             Publication.transition_legacy(first.s.operator.id, first.s.org.id, plan.fingerprint)

    assert {:ok, %{after: second_version}} = transition(second.s)

    for {studio, version, order} <- [
          {first.s, migrated,
           [
             {"/", [first.s.branch.id, first.b.id]},
             {first_a, [first.s.branch.id]},
             {first_b, [first.b.id]}
           ]},
          {second.s, second_version,
           [
             {second_b, [second.b.id]},
             {second_a, [second.s.branch.id]},
             {"/", [second.s.branch.id, second.b.id]}
           ]}
        ],
        {path, ids} <- order do
      data = form(studio, path)
      assert data["form_type"] == "classic"
      assert data["version"] == version
      assert data["content"]["branch_ids"] == ids
      assert data["content"]["theme"]["name"] == studio.org.name
      :sys.get_state(PublicCache)
    end

    assert form(first.s, "/form")["version"] == migrated
    assert form(first.s, first_b)["preselection"] == %{"branch_id" => first.b.id}

    assert form(
             first.s,
             first_b <> "?service_id=#{first.s.service.id}&performer_id=#{first.b_person.id}"
           )["preselection"] ==
             %{
               "branch_id" => first.b.id,
               "service_id" => first.s.service.id,
               "performer_id" => first.b_person.id
             }

    assert availability(first.s, first_a, first.s.branch, first.a_person) == before_a

    assert availability(first.s, first_b, first.b, first.b_person)["slots"] ==
             Enum.reject(before_b["slots"], &overlaps?(&1, old_visit))

    allowed = options(put_req_header(site(first.s), "origin", @origin), first_b <> "/bookings")
    assert response(allowed, 204)
    assert get_resp_header(allowed, "access-control-allow-origin") == [@origin]

    assert %{"data" => [^visit]} =
             book(first.s, first_b, "old-client", selection, token) |> json_response(200)

    assert [^old_visit] = booking_rows(first.s)
    repeat_path = first_b <> "/bookings/#{visit}/repeat"
    assert get(site(first.s), repeat_path).status in [401, 404]

    assert %{"data" => %{"branch_id" => b_id, "service_id" => service}} =
             get(authenticated(site(first.s), token), repeat_path) |> json_response(200)

    assert {b_id, service} == {first.b.id, first.s.service.id}

    assert get(authenticated(site(second.s), token), second_b <> "/bookings/#{visit}/repeat").status in [
             401,
             404
           ]

    assert %{"data" => [replacement]} =
             authenticated(site(first.s), token)
             |> put_req_header("idempotency-key", "move")
             |> post(first_b <> "/bookings/#{visit}/reschedule", %{
               selection: request(first.s, first.b, first.b_person, ~T[12:00:00])
             })
             |> json_response(200)

    assert %{"data" => [^replacement]} =
             authenticated(site(first.s), token)
             |> put_req_header("idempotency-key", "cancel")
             |> post(first_b <> "/bookings/#{replacement}/cancel", %{reason: "Change of plans"})
             |> json_response(200)

    rows = booking_rows(first.s)

    assert Enum.map(rows, &{&1.branch_id, &1.status}) == [
             {first.b.id, :cancelled},
             {first.b.id, :cancelled}
           ]

    assert booking_rows(second.s) == []

    assert {:ok, %{version: ^source}} =
             Publication.rollback(first.s.operator.id, first.s.org.id, page_id, source, migrated)

    assert form(first.s, "/form")["form_type"] == "legacy"
    assert booking_rows(first.s) == rows

    assert {:ok, %{current: ^source, versions: [_converted, _previous]}} =
             Publication.versions(first.s.owner.id, first.s.org.id, page_id)
  end

  test "an incompatible mixed publication remains live, then moves to Custom when group sessions are available" do
    f = fixture("transition-mixed", %{"paths" => ["free_order", "group_schedule"]})
    assert {:ok, blocked} = Publication.plan_legacy_transition(f.s.operator.id, f.s.org.id)
    assert [%{target_type: "custom", blockers: blockers}] = blocked.forms
    assert :no_group_offers in blockers
    assert :group_module_required in blockers

    assert {:error, {:incompatible_transition, _}} =
             Publication.transition_legacy(f.s.operator.id, f.s.org.id, blocked.fingerprint)

    assert form(f.s, "/form")["version"] == f.version
    assert booking_rows(f.s) == []

    {:ok, _} =
      Organizations.set_blocks(f.s.operator.id, f.s.org.id, [
        :online_booking,
        :group_classes,
        :passes_and_gift_cards
      ])

    %{sessions: [session]} = series(f.s, f.a_person, [moment(f.s, ~T[11:00:00])])
    assert {:ok, %{after: version, type: "custom", id: id}} = transition(f.s)
    assert data = form(f.s, "/form")
    assert data["version"] == version

    assert data["content"]["conditional"] ==
             Map.merge(ConditionalPaths.defaults(), %{"kind" => "mixed"})

    assert data["group_branch_ids"] == [f.s.branch.id]

    assert %{"sessions" => [%{"session_id" => session_id}]} =
             get(
               site(f.s),
               "/form/availability?view=groups&branch_id=#{f.s.branch.id}&date=#{f.s.day}"
             )
             |> json_response(200)
             |> Map.fetch!("data")

    assert session_id == session.id

    assert {:ok, %{revision: revision}} =
             Publication.save_draft(
               f.s.owner.id,
               f.s.org.id,
               id,
               %{
                 "form_type" => "custom",
                 "individual" =>
                   IndividualScenario.defaults()
                   |> Map.put("performer_mode", "hide_any")
                   |> Map.put("links", %{
                     "fixed" => %{
                       "mode" => "fixed",
                       "branch_id" => f.s.branch.id,
                       "performer_id" => f.a_person.id
                     }
                   }),
                 "conditional" => Map.put(ConditionalPaths.defaults(), "kind", "mixed")
               },
               nil
             )

    assert {:ok, _} = Publication.mark_ready(f.s.owner.id, f.s.org.id, id, revision, nil)

    assert {:ok, %{version: next_version}} =
             Publication.publish(
               f.s.operator.id,
               f.s.org.id,
               id,
               revision,
               "theme-and-link",
               version
             )

    assert {:ok, {^next_version, %{"legacy_booking_api" => true}}} =
             OrganizationStorage.run(f.s.org.id, fn ->
               case Publication.current(f.s.org.id) do
                 {:ok, version, content} -> {:ok, {version, content}}
                 error -> error
               end
             end)

    fixed = "/form/l/fixed"
    assert form(f.s, fixed)["locked"]["performer_id"] == f.a_person.id

    assert %{"data" => %{"slots" => [], "sessions" => []}} =
             get(site(f.s), fixed <> "/availability", %{
               branch_id: f.b.id,
               service_id: f.s.service.id,
               performer_id: f.b_person.id,
               date: to_string(f.s.day)
             })
             |> json_response(200)

    assert %{"error" => error} =
             book(
               f.s,
               fixed,
               "fixed-tokenless",
               request(f.s, f.s.branch, f.a_person, ~T[12:00:00])
             )
             |> json_response(409)

    assert error == "offer_changed"
    assert booking_rows(f.s) == []

    terms =
      Map.merge(ConditionalPaths.defaults(), %{"kind" => "mixed", "pass_mode" => "required"})

    assert {:ok, %{revision: revision}} =
             Publication.save_draft(f.s.owner.id, f.s.org.id, id, %{"conditional" => terms}, nil)

    assert {:ok, _} = Publication.mark_ready(f.s.owner.id, f.s.org.id, id, revision, nil)

    assert {:ok, _} =
             Publication.publish(
               f.s.operator.id,
               f.s.org.id,
               id,
               revision,
               "requires-pass",
               next_version
             )

    assert %{"error" => "pass_required"} =
             book(f.s, "/form", "requires-pass", %{
               branch_id: f.s.branch.id,
               session_id: session.id
             })
             |> json_response(422)

    assert booking_rows(f.s) == []
  end

  test "withdrawing a converted form cannot publish its approved Legacy draft as another version" do
    f = fixture("transition-withdraw")
    assert {:ok, %{after: version, id: id}} = transition(f.s)
    assert {:ok, ^id} = Publication.unpublish(f.s.operator.id, f.s.org.id, id, version)

    assert {:error, :legacy_draft_needs_conversion} =
             Publication.publish(f.s.operator.id, f.s.org.id, id, 1, "old-ready-draft", nil)

    assert {:ok, %{current: nil, versions: [_, _]}} =
             Publication.versions(f.s.owner.id, f.s.org.id, id)

    assert {:ok, %{version: old}} =
             Publication.rollback(f.s.operator.id, f.s.org.id, id, f.version, nil)

    assert old == f.version
    assert form(f.s, "/form")["form_type"] == "legacy"
  end

  test "Legacy group timetable becomes a Custom group page with the same session and terms" do
    conditional = Map.put(ConditionalPaths.defaults(), "group_layout", "week")

    f =
      fixture("transition-group", %{"paths" => ["group_schedule"], "conditional" => conditional})

    {:ok, _} =
      Organizations.set_blocks(f.s.operator.id, f.s.org.id, [:online_booking, :group_classes])

    %{sessions: [session]} = series(f.s, f.a_person, [moment(f.s, ~T[10:00:00])])

    before = availability(f.s, "/form", f.s.branch, f.a_person)
    assert [old_session] = before["sessions"]
    assert {:ok, %{type: "custom"}} = transition(f.s)
    assert availability(f.s, "/form", f.s.branch, f.a_person) == before

    data = form(f.s, "/form?session_id=#{session.id}")
    assert data["content"]["conditional"] == %{conditional | "kind" => "group"}
    assert data["preselection"]["session_id"] == session.id

    assert %{"data" => %{"sessions" => [row]}} =
             get(site(f.s), "/form/availability", %{
               view: "groups",
               branch_id: f.s.branch.id,
               date: to_string(f.s.day)
             })
             |> json_response(200)

    terms = ~w(starts_at ends_at price_minor duration_minutes currency)
    assert Map.take(row, terms) == Map.take(old_session, terms)
    assert row["session_id"] == session.id

    assert %{"data" => [id]} =
             book(f.s, "/form", "group-transition", %{
               branch_id: f.s.branch.id,
               session_id: session.id,
               offer_token: row["offer_token"]
             })
             |> json_response(200)

    assert [%Booking{id: ^id, status: :confirmed, session_id: session_id}] = booking_rows(f.s)
    assert session_id == session.id
  end

  test "an equivalent draft keeps the old API when optional settings are serialized explicitly" do
    content =
      Publication.defaults()
      |> Map.put("paths", ["free_order", "group_schedule"])
      |> Ritmica.Publication.DraftUpgrade.convert()

    cosmetic =
      content
      |> Map.put("branch_ids", [])
      |> Map.put("theme", %{"name" => "Changed name"})
      |> put_in(["individual", "service_id"], nil)
      |> put_in(["individual", "performer_id"], nil)
      |> put_in(["blocks", "booking"], %{"service_id" => nil, "specific" => false})

    assert LegacyTransition.same_api?(content, cosmetic)
    refute LegacyTransition.same_api?(content, Map.put(cosmetic, "branch_ids", [1]))

    refute LegacyTransition.same_api?(
             content,
             put_in(cosmetic, ["conditional", "pass_mode"], "required")
           )
  end

  defp fixture(slug, overrides \\ %{}) do
    s = provisioned_studio(slug)
    public!(s)
    b = add_branch(s, "West")
    a_person = performer(s, "Anna")
    b_person = performer(s, "Boris", b)
    shift(s, a_person)
    shift(s, b_person, %{}, b)

    attrs =
      Map.merge(
        %{
          "form_type" => nil,
          "paths" => ["preselected"],
          "branch_ids" => [s.branch.id, b.id],
          "theme" => %{"name" => slug},
          "blocks" => %{
            "booking" => %{
              "service_id" => s.service.id,
              "performer_id" => a_person.id,
              "specific" => true
            }
          },
          "origins" => [@origin]
        },
        overrides
      )

    assert {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, attrs)

    SiteAddresses.permanent(s.org.id)
    |> Ecto.Changeset.change(dns: :verified, https: :verified, verified_at: DateTime.utc_now())
    |> Repo.update!()

    assert {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, 1)

    assert {:ok, %{version: version}} =
             Publication.publish(s.operator.id, s.org.id, 1, "initial-release")

    %{s: s, b: b, a_person: a_person, b_person: b_person, version: version}
  end

  defp transition(s) do
    with {:ok, plan} <- Publication.plan_legacy_transition(s.operator.id, s.org.id),
         {:ok, [result]} <-
           Publication.transition_legacy(s.operator.id, s.org.id, plan.fingerprint),
         do: {:ok, result}
  end

  defp branch_path(s, branch), do: "/" <> SiteAddresses.branch_path(s.org.id, branch.id)

  defp site(s), do: %{build_conn() | host: SiteAddresses.permanent(s.org.id).host}

  defp form(s, path), do: site(s) |> get(path) |> json_response(200) |> Map.fetch!("data")

  defp availability(s, path, branch, person) do
    get(site(s), path <> "/availability", %{
      branch_id: branch.id,
      service_id: s.service.id,
      performer_id: person.id,
      date: to_string(s.day)
    })
    |> json_response(200)
    |> Map.fetch!("data")
  end

  defp request(s, branch, person, time) do
    %{
      branch_id: branch.id,
      service_id: s.service.id,
      performer_id: person.id,
      starts_at: moment(%{s | branch: branch}, time) |> DateTime.to_iso8601()
    }
  end

  defp book(s, path, key, selection, token \\ nil) do
    site(s)
    |> authenticated(token)
    |> put_req_header("origin", @origin)
    |> put_req_header("idempotency-key", key)
    |> post(path <> "/bookings", %{name: "Client", phone: @phone, requests: [selection]})
  end

  defp authenticated(conn, nil), do: conn
  defp authenticated(conn, token), do: put_req_header(conn, "authorization", "Bearer " <> token)

  defp login(s, branch) do
    ref = {s.org.slug, {:branch, :primary, branch.id}, @origin}
    assert {:ok, flow} = ClientLogin.begin(ref, %{"branch_id" => branch.id})
    assert {:ok, attempt} = ClientLogin.start(ref, flow.token, :call, %{"phone" => @phone})
    assert {:ok, result} = ClientLogin.verify(ref, flow.token, :call, attempt.state, %{})
    Map.get(result, :token, flow.token)
  end

  defp booking_rows(s) do
    assert {:ok, rows} =
             OrganizationStorage.run(s.org.id, fn ->
               {:ok, Repo.all(from(b in Booking, order_by: b.id))}
             end)

    rows
  end

  defp overlaps?(slot, visit) do
    {:ok, starts, _} = DateTime.from_iso8601(slot["starts_at"])
    {:ok, ends, _} = DateTime.from_iso8601(slot["ends_at"])
    from = DateTime.add(starts, -slot["buffer_before_minutes"], :minute)
    to = DateTime.add(ends, slot["buffer_after_minutes"], :minute)
    visit_from = DateTime.add(visit.starts_at, -slot["buffer_before_minutes"], :minute)
    visit_to = DateTime.add(visit.ends_at, slot["buffer_after_minutes"], :minute)
    DateTime.before?(from, visit_to) and DateTime.after?(to, visit_from)
  end
end

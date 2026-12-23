defmodule Ritmica.ClassicBookingTest do
  use Ritmica.DataCase, async: true

  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3]
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures, only: [add_branch: 2, account: 1, grant: 4]

  alias Ritmica.{Bookings, Identity, Publication, Repo, SiteAddresses}
  alias Ritmica.Scheduling.{Booking, BookingWeek, Calendar, Projection}

  @endpoint RitmicaWeb.Endpoint

  setup do
    studio = studio("classic-booking")
    public!(studio)

    {:ok, address} =
      SiteAddresses.claim(studio.operator.id, studio.org.id, :subdomain, studio.org.slug)

    {:ok, _} = SiteAddresses.verify(studio.operator.id, studio.org.id, address.id)
    {:ok, _} = SiteAddresses.set_primary(studio.operator.id, studio.org.id, address.id)
    anna = performer(studio, "Анна")
    ira = performer(studio, "Ира")

    offer(studio, anna, studio.branch, %{price_minor: 300_000, duration_minutes: 60, public: true})

    offer(studio, ira, studio.branch, %{price_minor: 360_000, duration_minutes: 75, public: true})
    shift(studio, anna)
    shift(studio, ira)
    {page, path} = publish(studio, "classic", [studio.branch.id])

    %{studio: studio, anna: anna, ira: ira, path: path, page: page}
  end

  test "reviewed page switch preserves all paths, access, live shifts and bookings", c do
    s = c.studio
    actor = s.operator.id
    org = s.org.id
    id = c.page.id
    {:ok, plan} = Publication.plan_legacy_transition(actor, org)

    assert [%{page_blockers: [], page_drafts: [%{branch_id: branch}], source_version: old}] =
             plan.forms

    assert branch == s.branch.id
    assert {:error, _} = Publication.switch_booking_page(s.owner.id, org, id, plan.fingerprint)
    assert {:error, :stale_transition} = Publication.switch_booking_page(actor, org, id, "old")
    host = URI.parse(plan.address).host

    check = fn version ->
      for path <- [
            "/",
            "/form",
            "/f/classic",
            "/" <> SiteAddresses.branch_path(org, branch),
            c.path,
            "/public/#{s.org.slug}/form"
          ] do
        conn =
          if String.starts_with?(path, "/public/"),
            do: build_conn(),
            else: %{build_conn() | host: host}

        data =
          get(conn, path, %{service_id: s.service.id, performer_id: c.anna.id})
          |> json_response(200)
          |> Map.fetch!("data")

        assert data["version"] == version
        assert data["preselection"]["performer_id"] == c.anna.id
        assert data["content"]["booking_page"] == true == (version != old)
        assert get(conn, path, %{branch_id: 999_999}).status in [400, 404, 422]

        assert get(conn, path, %{mode: "inline", embed_origin: "https://denied.example.test"}).status in [
                 403,
                 404
               ]
      end
    end

    check.(old)

    assert {:ok, %{version: next}} =
             Publication.switch_booking_page(actor, org, id, plan.fingerprint)

    assert {:ok, %{version: ^next}} =
             Publication.switch_booking_page(actor, org, id, plan.fingerprint)

    assert {:ok, %{versions: [_, _]}} = Publication.versions(actor, org, id)
    check.(next)
    attrs = %{"type" => "classic", "name" => "New", "slug" => "new"}
    assert {:error, _} = Publication.create_form(s.owner.id, org, attrs)
    assert %{"data" => [visit]} = book(c, hd(options(c)), "after-switch") |> json_response(200)
    second = account("Second owner")
    grant(s.operator, s.org, second, :owner)
    {:ok, _} = Identity.revoke_member(s.owner.id, org, second.id)
    added = shift(s, c.anna, %{weekday: nil, day: Date.add(s.day, 2)})
    assert {:error, {:stale, ^next}} = Publication.rollback(actor, org, id, old, old)
    assert {:ok, %{version: ^old}} = Publication.rollback(actor, org, id, old, next)
    check.(old)
    assert {:error, :forbidden} = Publication.preview(second.id, org, id)
    assert Repo.get!(Booking, visit).status == :confirmed
    assert Repo.get!(added.__struct__, added.id).id == added.id
    assert {:ok, _} = Publication.create_form(s.owner.id, org, attrs)
  end

  test "published staff photos are exposed only for offerings in the selected branch", c do
    original = File.read!("scripts/demo_assets/sorella/team/01.webp")
    photo = "data:image/webp;base64," <> Base.encode64(original)

    assert {:ok, _} =
             Ritmica.Catalog.update_performer(c.studio.owner.id, c.studio.org.id, c.anna.id, %{
               photo_data: photo
             })

    catalog =
      get(build_conn(), c.path <> "/catalog", %{"format" => "compact"})
      |> json_response(200)
      |> Map.fetch!("data")

    assert Enum.find(catalog["performers"], &(&1["id"] == c.anna.id))["photo_available"]
    refute Enum.find(catalog["performers"], &(&1["id"] == c.ira.id))["photo_available"]

    path = c.path <> "/staff-photo"
    params = %{id: c.anna.id, branch_id: c.studio.branch.id}
    assert <<"RIFF", _::binary>> = get(build_conn(), path, params) |> response(200)
    assert get(build_conn(), path, %{params | branch_id: -1}).status == 404
    assert get(build_conn(), path, %{params | id: c.ira.id}).status == 404
  end

  test "seven local dates and grouped starts lead to exact offers and a stable command result",
       c do
    today = Calendar.local_date(DateTime.utc_now(), c.studio.branch)
    next_week = Date.add(today, 7)
    assert %{"days" => [%{"date" => first} | rest]} = read(c, view: "week")
    assert first == Date.to_iso8601(today)
    assert length(rest) == 6

    assert %{"days" => days, "times" => times} =
             read(c, view: "week", week_start: next_week, date: c.studio.day)

    assert Enum.map(days, & &1["available"]) == [true, false, false, false, false, false, false]
    assert Enum.find(times, &(&1["starts_at"] == starts(c)))["count"] == 2

    assert %{"times" => ira_times} =
             read(c,
               view: "week",
               week_start: next_week,
               date: c.studio.day,
               performer_id: c.ira.id
             )

    assert Enum.find(ira_times, &(&1["starts_at"] == starts(c)))["count"] == 1

    assert %{"form_version" => version, "starts" => groups} =
             read(c, view: "starts", date: c.studio.day)

    assert is_integer(version)
    assert [group] = Enum.filter(groups, &(&1["starts_at"] == starts(c)))
    assert group["choice_required"]
    assert group["price_from_minor"] == 300_000
    assert Enum.map(group["options"], & &1["performer_id"]) == [c.anna.id, c.ira.id]

    assert [anna, ira] = options(c)

    assert {anna["performer_id"], anna["price_minor"], anna["duration_minutes"]} ==
             {c.anna.id, 300_000, 60}

    assert {ira["performer_id"], ira["price_minor"], ira["duration_minutes"]} ==
             {c.ira.id, 360_000, 75}

    assert %{
             "data" => [visit],
             "visits" => [%{"id" => visit, "price_minor" => 300_000, "performer_name" => "Анна"}]
           } = book(c, anna, "claim") |> json_response(200)

    assert %{"data" => [^visit], "visits" => [%{"id" => ^visit}]} =
             book(c, anna, "claim") |> json_response(200)

    assert %{"error" => "idempotency_conflict"} = book(c, ira, "claim") |> json_response(409)

    assert %{"error" => "unavailable"} =
             book(c, anna, "lost-slot", "+79991234569") |> json_response(409)

    assert [remaining] = options(c)
    assert remaining["performer_id"] == c.ira.id

    assert %Booking{
             status: :confirmed,
             performer_id: performer,
             branch_id: branch,
             price_minor: 300_000,
             comment: "Нужен коврик",
             terms: terms
           } = Repo.get!(Booking, visit)

    assert performer == c.anna.id
    assert branch == c.studio.branch.id
    assert terms["duration_minutes"] == 60
    assert terms["booking_form"]["form_id"] == c.page.id
    assert Repo.aggregate(Booking, :count) == 1
    assert Repo.aggregate(Ritmica.Payments.Attempt, :count) == 0
    assert Repo.aggregate(Projection, :count) > 0

    assert {:ok, [^visit]} =
             Bookings.cancel(
               c.studio.owner.id,
               c.studio.org.id,
               "cancel",
               visit,
               "Просьба клиента"
             )

    assert Enum.map(options(c), & &1["performer_id"]) == [c.anna.id, c.ira.id]
  end

  test "the first week follows the branch calendar across a month boundary", c do
    read = fn first ->
      BookingWeek.read(
        c.studio.org.id,
        c.studio.branch.id,
        c.studio.service.id,
        :any,
        first,
        nil,
        nil,
        ~U[2027-01-30 21:15:00Z]
      )
    end

    assert {:ok, %{today: ~D[2027-01-31], days: first}} = read.(nil)
    assert Enum.map(first, & &1.date) == Enum.to_list(Date.range(~D[2027-01-31], ~D[2027-02-06]))
    assert {:ok, %{days: second}} = read.(~D[2027-02-07])
    assert Enum.map(second, & &1.date) == Enum.to_list(Date.range(~D[2027-02-07], ~D[2027-02-13]))
    assert {:error, :invalid_selection} = read.(~D[2027-01-30])
  end

  test "catalog edits invalidate the cache and an open quote requires fresh consent", c do
    [old, _] = options(c)

    assert catalog(c)["offerings"]
           |> Enum.find(&(&1["performer"]["id"] == c.anna.id))
           |> Map.fetch!("price_minor") == 300_000

    offer(c.studio, c.anna, c.studio.branch, %{
      price_minor: 420_000,
      duration_minutes: 90,
      public: true
    })

    assert catalog(c)["offerings"]
           |> Enum.find(&(&1["performer"]["id"] == c.anna.id))
           |> Map.fetch!("price_minor") == 420_000

    assert %{"error" => "offer_changed"} = book(c, old, "stale") |> json_response(409)

    assert %{"error" => "offer_changed"} =
             book(c, Map.put(old, "performer_id", c.ira.id), "substituted") |> json_response(409)

    assert Repo.aggregate(Booking, :count) == 0
    assert [fresh, _] = options(c)
    assert fresh["duration_minutes"] == 90
    assert %{"data" => [visit]} = book(c, fresh, "stale") |> json_response(200)
    assert Repo.get!(Booking, visit).price_minor == 420_000

    assert {:ok, :dismissed} =
             Identity.dismiss_staff(c.studio.owner.id, c.studio.org.id, {:performer, c.ira.id})

    assert [%{"performer" => %{"id" => anna}}] = catalog(c)["offerings"]
    assert anna == c.anna.id
    assert options(c) == []
  end

  test "repeated local hours stay distinct and only differing terms require choice" do
    first = DateTime.shift_zone!(~U[2026-10-25 00:30:00Z], "Europe/Berlin")
    second = DateTime.shift_zone!(~U[2026-10-25 01:30:00Z], "Europe/Berlin")
    assert DateTime.to_time(first) == DateTime.to_time(second)

    row = %{
      starts_at: first,
      performer_id: 1,
      duration_minutes: 60,
      price_minor: 150_000,
      currency: "RUB",
      prepayment_required: false
    }

    other = %{row | performer_id: 2}

    assert [%{choice_required: false, options: [^row, ^other]}, %{starts_at: ^second}] =
             Ritmica.PublicBooking.Starts.group([row, other, %{row | starts_at: second}])

    for change <- [%{duration_minutes: 75}, %{prepayment_required: true}, %{currency: "EUR"}] do
      assert [%{choice_required: true, price_from_minor: nil}] =
               Ritmica.PublicBooking.Starts.group([row, Map.merge(other, change)])
    end
  end

  test "online-only payment requires a new signed confirmation", c do
    {:ok, _} =
      Ritmica.Organizations.set_blocks(c.studio.operator.id, c.studio.org.id, [
        :online_booking,
        :payments
      ])

    [old | _] = options(c)
    assert old["prepayment_required"] == false
    s = c.studio

    assert {:ok, _} =
             Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
               payment_modes: ["online"]
             })

    assert %{"error" => "offer_changed"} = book(c, old, "payment-change") |> json_response(409)
    assert Repo.aggregate(Booking, :count) == 0
    assert hd(options(c))["prepayment_required"]
  end

  test "contact errors identify the form field without allocating a visit", c do
    [offer | _] = options(c)

    assert %{"error" => "invalid_input", "fields" => ["phone"]} =
             book(c, offer, "invalid-phone", "123") |> json_response(422)

    assert Repo.aggregate(Booking, :count) == 0

    assert %{"error" => "customer_exists"} =
             book(c, offer, "invalid-phone", c.studio.customer.phone) |> json_response(422)

    assert %{"data" => [_]} = book(c, offer, "invalid-phone") |> json_response(200)
  end

  test "quote and calendar are scoped to the released form and branch", c do
    [quote | _] = options(c)
    {_, another_path} = publish(c.studio, "second", [c.studio.branch.id])

    assert %{"error" => "offer_changed"} =
             book(%{c | path: another_path}, quote, "foreign-quote") |> json_response(409)

    outside = add_branch(c.studio, "Сокол")

    assert %{"error" => "not_found"} =
             request(c, view: "week", branch_id: outside.id) |> json_response(404)

    assert %{"error" => "invalid_preselection"} =
             get(build_conn(), c.path, %{branch_id: outside.id}) |> json_response(422)

    assert %{"error" => "invalid_selection"} =
             request(c, view: "week", week_start: Date.add(c.studio.day, 365))
             |> json_response(422)

    assert %{"data" => %{"preselection" => selection}} =
             get(build_conn(), c.path, %{
               branch_id: c.studio.branch.id,
               service_id: c.studio.service.id,
               performer_id: c.anna.id,
               starts_at: starts(c)
             })
             |> json_response(200)

    assert selection["starts_at"] == starts(c)

    assert %{"error" => "not_found"} =
             get(build_conn(), c.path <> "/catalog", %{
               detail: "service",
               id: c.studio.service.id,
               branch_id: outside.id
             })
             |> json_response(404)

    assert Repo.aggregate(Booking, :count) == 0
  end

  defp publish(studio, slug, branches) do
    org = studio.org.id

    {:ok, page} =
      Publication.create_form(studio.owner.id, org, %{
        "name" => slug,
        "slug" => slug,
        "type" => "classic",
        "branch_ids" => branches
      })

    {:ok, _} = Publication.mark_ready(studio.owner.id, org, page.id, 1, nil)
    {:ok, _} = Publication.publish(studio.operator.id, org, page.id, 1, slug, nil)
    {page, "/public/#{studio.org.slug}/f/#{slug}"}
  end

  defp starts(c), do: DateTime.to_iso8601(moment(c.studio, ~T[10:00:00]))

  defp options(c) do
    read(c, view: "time", week_start: c.studio.day, date: c.studio.day, starts_at: starts(c))[
      "options"
    ]
  end

  defp request(c, filters) do
    params =
      Keyword.merge([branch_id: c.studio.branch.id, service_id: c.studio.service.id], filters)

    get(
      build_conn(),
      c.path <> "/availability",
      Map.new(params, fn {k, v} -> {k, to_string(v)} end)
    )
  end

  defp read(c, filters), do: request(c, filters) |> json_response(200) |> Map.fetch!("data")

  defp catalog(c),
    do: get(build_conn(), c.path <> "/catalog") |> json_response(200) |> Map.fetch!("data")

  defp book(c, quote, key, phone \\ "+79991234568") do
    request =
      quote
      |> Map.take(~w(performer_id service_id starts_at offer_token))
      |> Map.merge(%{"branch_id" => c.studio.branch.id, "comment" => "Нужен коврик"})

    build_conn()
    |> put_req_header("idempotency-key", key)
    |> post(c.path <> "/bookings", %{
      "name" => "Гость формы",
      "phone" => phone,
      "requests" => [request]
    })
  end
end

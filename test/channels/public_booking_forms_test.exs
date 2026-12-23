defmodule Ritmica.PublicBookingFormsTest do
  use Ritmica.DataCase, async: true

  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3, get_resp_header: 2]
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures, only: [add_branch: 2, publish_site: 3]

  alias Ritmica.{Publication, Repo, SiteAddresses}
  alias Ritmica.Scheduling.Booking

  @endpoint RitmicaWeb.Endpoint

  test "public slug resolution excludes internal settings and staff role policies" do
    %{org: org} = studio("public-company-scope")
    slug = "  " <> String.upcase(org.slug) <> "  "
    assert {:ok, public} = Ritmica.Access.Forms.public_organization(slug)
    assert public == Map.take(org, [:id, :slug, :name, :enabled_blocks])
    assert {:ok, %{id: org.id}} == Ritmica.Scheduling.public_organization(slug)
    assert {:error, :not_found} = Ritmica.Access.Forms.public_organization(nil)
  end

  test "only an address in the registry can serve a tenant and verified previous hosts retain links" do
    s = studio("old-form-host")
    public!(s)
    actor = s.operator.id
    org = s.org.id
    old_host = "old-form-host.ritmica.local"
    new_host = "new-form-host.ritmica.local"
    origin = "https://partner.example:8443"

    {:ok, _} =
      Publication.save_draft(actor, org, %{"origins" => ["https://Partner.Example:8443"]})

    {:ok, live} = publish_site(s.operator, s.owner, s.org)
    {:ok, new} = SiteAddresses.claim(actor, org, :subdomain, "new-form-host")

    assert response(get(site(new_host), "/form"), 404)
    assert {:error, :address_not_ready} = SiteAddresses.set_primary(actor, org, new.id)
    {:ok, _} = SiteAddresses.verify(actor, org, new.id)
    assert {:error, :stale_address} = SiteAddresses.set_primary(actor, org, new.id, nil)
    {:ok, _} = SiteAddresses.set_primary(actor, org, new.id)

    assert form(site(new_host), "/")["version"] == live.version
    assert form(site(old_host), "/form")["version"] == live.version

    assert {:ok, [%{url: "https://new-form-host.ritmica.local/form"}]} =
             Publication.published_links(s.owner.id, org)

    assert {:ok, ^live} = Publication.publish(actor, org, 1, "test-release:1")

    allowed = options(put_req_header(site(old_host), "origin", origin), "/form/bookings")
    assert response(allowed, 204)
    assert get_resp_header(allowed, "access-control-allow-origin") == [origin]

    denied =
      options(put_req_header(site(old_host), "origin", "https://" <> new_host), "/form/bookings")

    assert response(denied, 403)
    assert get_resp_header(denied, "access-control-allow-origin") == []
    assert get_resp_header(denied, "vary") == ["Accept, Origin"]

    forwarded = put_req_header(site("unregistered.ritmica.local"), "x-forwarded-host", old_host)
    assert response(get(forwarded, "/public/#{s.org.slug}/form"), 404)
    assert response(get(site(new_host), "/admin/sign-in"), 404)
  end

  test "root, named routes and old URLs keep independent form histories and booking scopes" do
    studio = studio("forms-studio")
    other = studio("forms-other")
    public!(studio)
    public!(other)
    org = studio.org.id
    operator = studio.operator.id
    owner = studio.owner.id

    {:ok, _} =
      Ritmica.Organizations.update_branch(owner, org, studio.branch.id, %{
        address: "Private-street"
      })

    first = performer(studio, "Анна")
    shift(studio, first)

    second_branch = add_branch(studio, "Сокол")
    second = performer(studio, "Ира", second_branch)
    shift(studio, second, %{}, second_branch)

    {:ok, legacy_page} =
      Publication.save_draft(owner, org, %{
        "form_type" => nil,
        "address_visible" => false,
        "paths" => ["performer_first"],
        "branch_ids" => [studio.branch.id],
        "theme" => %{"name" => "Арбат"}
      })

    {:ok, legacy} = publish_site(studio.operator, studio.owner, studio.org)
    {:ok, _} = Publication.save_draft(other.owner.id, other.org.id, %{})
    {:ok, _} = publish_site(other.operator, other.owner, other.org)

    host = studio.org.slug <> ".ritmica.local"
    legacy_path = "/public/#{studio.org.slug}/form"
    custom_path = "/public/#{studio.org.slug}/f/classes"

    assert form(site(host), "/")["form_id"] == legacy_page.id
    assert form(build_conn(), legacy_path)["form_type"] == "legacy"

    {:ok, custom} =
      Publication.create_form(owner, org, %{
        "name" => "Сокол",
        "slug" => "classes",
        "type" => "custom",
        "branch_ids" => [second_branch.id]
      })

    assert response(get(build_conn(), custom_path), 404)
    assert response(get(site(host), "/f/classes"), 404)
    assert {:error, :not_found} = Publication.preview(owner, org, custom.id + 100)

    assert {:error, :invalid_publication} =
             Publication.save_draft(
               owner,
               org,
               custom.id,
               %{"branch_ids" => [other.branch.id]},
               1
             )

    {:ok, %{revision: 2}} =
      Publication.save_draft(owner, org, custom.id, %{"theme" => %{"name" => "Сокол"}}, 1)

    assert {:error, {:stale, 2}} =
             Publication.save_draft(owner, org, custom.id, %{"paths" => ["time_first"]}, 1)

    {:ok, _} = Publication.mark_ready(owner, org, custom.id, 2, nil)
    {:ok, live} = Publication.publish(owner, org, custom.id, 2, "release", nil)
    assert {:ok, ^live} = Publication.publish(owner, org, custom.id, 2, "release", nil)
    assert live.url == "https://#{host}/f/classes"
    assert {:error, :not_found} = Publication.rollback(operator, org, custom.id, legacy.version)
    assert {:error, :not_found} = Publication.set_primary(operator, other.org.id, custom.id)

    assert form(site(host), "/")["version"] == legacy.version
    {:ok, _} = Publication.set_primary(operator, org, custom.id)
    assert form(site(host), "/")["version"] == live.version

    assert form(site(host), "/form?form_slug=classes&slug=#{other.org.slug}")["version"] ==
             legacy.version

    assert form(build_conn(), legacy_path)["version"] == legacy.version
    assert form(build_conn(), legacy_path)["content"]["paths"] == ["performer_first"]

    custom_form = form(build_conn(), custom_path)
    assert custom_form["form_id"] == custom.id
    assert custom_form["form_type"] == "custom"
    assert [%{"branch" => %{"id" => allowed_branch}}] = custom_form["catalog"]["offerings"]
    assert allowed_branch == second_branch.id
    assert form(site(host), "/f/classes")["version"] == live.version

    assert get(site(host), "/f/classes/catalog")
           |> json_response(200)
           |> get_in(["data", "offerings"]) ==
             custom_form["catalog"]["offerings"]

    {:ok, _} =
      Publication.save_draft(
        owner,
        org,
        custom.id,
        %{"theme" => %{"name" => "Только черновик"}},
        2
      )

    assert form(site(host), "/f/classes")["content"]["theme"]["name"] == "Сокол"

    html = site(host) |> put_req_header("accept", "text/html") |> get("/")
    root = html_response(html, 200)
    assert root =~ "Выберите локацию"
    assert root =~ "Сокол"

    for location <- Ritmica.SiteAddresses.branch_paths_for(org) do
      assert root =~ ~s(href="/#{location.path}")

      assert form(site(host), "/#{location.path}")["preselection"]["branch_id"] ==
               location.branch_id
    end

    for path <- ["/public/#{other.org.slug}/form", "/public/#{other.org.slug}/catalog"] do
      assert response(get(site(host), path), 404)
    end

    assert response(get(site("unknown.example"), custom_path), 404)
    assert response(get(site("unknown.example"), "/"), 404)
    assert response(get(site(other.org.slug <> ".ritmica.local"), "/f/classes"), 404)

    path =
      "/f/classes/availability?branch_id=#{studio.branch.id}&service_id=#{studio.service.id}&date=#{studio.day}"

    assert response(get(site(host), path), 404)
    assert response(get(site(host), "/f/classes?branch_id=#{other.branch.id}"), 422)

    legacy_flow = post(build_conn(), legacy_path <> "/login", %{}) |> json_response(200)
    token = legacy_flow["data"]["token"]

    assert response(
             get(
               put_req_header(build_conn(), "authorization", "Bearer #{token}"),
               custom_path <> "/login"
             ),
             404
           )

    attrs = booking(studio, studio.branch, first)
    assert response(book(site(host), "/f/classes", attrs, "attempt"), 404)

    assert response(
             book(site(host), "/f/classes", booking(other, other.branch, second), "foreign"),
             404
           )

    direct = "/" <> SiteAddresses.branch_path(org, studio.branch.id)

    forged =
      booking(studio, second_branch, second)
      |> Map.merge(%{
        "slug" => other.org.slug,
        "version" => live.version,
        "form_slug" => "classes"
      })

    assert response(book(site(host), direct, forged, "wrong-location"), 404)
    assert form(site(host), direct <> "?version=#{live.version}")["version"] == legacy.version
    assert response(get(site(host), direct <> "?performer_id=#{second.id}"), 422)

    assert Repo.aggregate(Booking, :count) == 0

    assert %{"data" => [first_visit], "visits" => [%{"branch_address" => nil}]} =
             book(site(host), "/form", attrs, "legacy-visit") |> json_response(200)

    assert %{"data" => [second_visit]} =
             book(
               site(host),
               "/f/classes",
               Map.put(booking(studio, second_branch, second), "phone", "+79991234569"),
               "custom-visit"
             )
             |> json_response(200)

    assert %Booking{branch_id: ^allowed_branch, terms: %{"booking_form" => identity}} =
             Repo.get!(Booking, second_visit)

    assert identity == %{"form_id" => custom.id, "version_id" => live.version}
    assert Repo.get!(Booking, first_visit).terms["booking_form"]["form_id"] == legacy_page.id

    {:ok, _} = Publication.unpublish(operator, org, custom.id, live.version)
    remaining = Ritmica.SiteAddresses.branch_path(org, studio.branch.id)
    root = site(host) |> put_req_header("accept", "text/html") |> get("/?lang=en")
    assert redirected_to(root, 302) == "/#{remaining}?lang=en"
    assert response(get(site(host), "/"), 404)
    assert response(get(site(host), "/f/classes"), 404)
    assert form(site(host), "/form")["version"] == legacy.version
    assert {:ok, _} = Publication.rollback(operator, org, custom.id, live.version, nil)
    assert form(site(host), "/")["version"] == live.version
    assert Repo.aggregate(Booking, :count) == 2
  end

  test "a claimed but unverified host cannot serve a publication" do
    studio = studio("forms-host")
    public!(studio)
    {:ok, _} = Publication.save_draft(studio.owner.id, studio.org.id, %{})
    {:ok, _} = publish_site(studio.operator, studio.owner, studio.org)
    {:ok, _} = SiteAddresses.claim(studio.operator.id, studio.org.id, :custom, "pending.example")
    assert response(get(site("pending.example"), "/form"), 404)
    assert response(get(site("pending.example"), "/public/#{studio.org.slug}/form"), 404)
  end

  test "consented funnel pins a released form, ignores injected fields and counts a retried booking once" do
    s = studio("form-funnel")
    public!(s)
    person = performer(s, "Анна")
    shift(s, person)

    {:ok, _} =
      Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
        "public_name_en" => "Reformer class"
      })

    {:ok, _} =
      Publication.save_draft(s.operator.id, s.org.id, %{
        "form_type" => nil,
        "locale" => "en",
        "bilingual" => true,
        "analytics_enabled" => true,
        "origins" => ["https://partner.example"],
        "theme" => %{"description" => "Описание студии"},
        "consents" => [
          %{
            "purpose" => "analytics",
            "version" => "one",
            "required" => false,
            "text" => "Статистика"
          }
        ]
      })

    {:ok, live} = publish_site(s.operator, s.owner, s.org)
    path = "/public/#{s.org.slug}/form"

    html = build_conn() |> put_req_header("accept", "text/html") |> get(path <> "?source=maps")
    body = html_response(html, 200)
    assert body =~ ~s(<html lang="en">)
    assert body =~ "About the studio"
    assert body =~ "Описание студии"
    assert body =~ "Reformer class"
    assert [_, token] = Regex.run(~r/data-funnel-token="([^"]+)"/, body)

    russian = build_conn() |> put_req_header("accept", "text/html") |> get(path <> "?lang=ru")
    assert html_response(russian, 200) =~ ~s(<html lang="ru">)

    params = %{
      "token" => token,
      "consent" => true,
      "steps" => ["opened", "contacts", "submitted"],
      "phone" => "+79990000000",
      "source" => "forged",
      "version_id" => -1
    }

    assert response(post(build_conn(), path <> "/funnel", %{params | "consent" => false}), 422)

    assert response(
             post(build_conn(), path <> "/funnel", %{params | "steps" => ["confirmed"]}),
             422
           )

    assert response(
             post(build_conn(), path <> "/funnel", %{params | "token" => token <> "x"}),
             422
           )

    denied = put_req_header(build_conn(), "origin", "https://outside.example")
    assert response(post(denied, path <> "/funnel", params), 403)

    for _ <- 1..2 do
      assert %{"data" => "accepted"} =
               post(build_conn(), path <> "/funnel", params) |> json_response(200)
    end

    entries = Repo.all(Ritmica.Publication.Funnel.Entry)
    assert length(entries) == 3
    assert Enum.all?(entries, &(&1.source == "maps" and &1.version_id == live.version))

    attrs =
      Map.merge(booking(s, s.branch, person), %{
        "funnel" => token,
        "consents" => %{"analytics" => true}
      })

    confirmation = book(build_conn(), path, attrs, "funnel-one") |> json_response(200)
    assert %{"data" => [id]} = confirmation
    assert book(build_conn(), path, attrs, "funnel-one") |> json_response(200) == confirmation
    assert Repo.get!(Booking, id).terms["booking_journey"] == hd(entries).journey

    site =
      build_conn()
      |> put_req_header("accept", "text/html")
      |> get(path <> "?source=site")
      |> html_response(200)

    assert [_, site_token] = Regex.run(~r/data-funnel-token="([^"]+)"/, site)
    assert response(post(build_conn(), path <> "/funnel", %{params | "token" => site_token}), 200)
    [request] = attrs["requests"]
    later = %{request | "starts_at" => DateTime.to_iso8601(moment(s, ~T[11:00:00]))}

    site_attrs = %{
      attrs
      | "phone" => "+79991234569",
        "funnel" => site_token,
        "requests" => [later]
    }

    assert %{"data" => [_]} =
             book(build_conn(), path, site_attrs, "funnel-site") |> json_response(200)

    latest = %{request | "starts_at" => DateTime.to_iso8601(moment(s, ~T[12:00:00]))}

    declined = %{
      attrs
      | "phone" => "+79991234560",
        "consents" => %{"analytics" => false},
        "requests" => [latest]
    }

    assert %{"data" => [declined_id]} =
             book(build_conn(), path, declined, "funnel-declined") |> json_response(200)

    refute Map.has_key?(Repo.get!(Booking, declined_id).terms, "booking_journey")

    assert {:ok, report} =
             Ritmica.Publication.Funnel.report(s.owner.id, s.org.id, hd(entries).form_id)

    assert report
           |> Enum.filter(&(&1.step == "individual_confirmed"))
           |> Enum.map(&{&1.source, &1.count})
           |> Enum.sort() == [{"maps", 1}, {"site", 1}]
  end

  test "a local page overrides primary and closes direct, embedded and stale booking requests" do
    s = studio("location-visible")
    public!(s)
    org = s.org.id
    actor = s.owner.id
    first_person = performer(s)
    shift(s, first_person)
    other = add_branch(s, "Park")
    person = performer(s, "Local trainer", other)
    shift(s, person, %{}, other)
    {:ok, _} = Publication.save_draft(actor, org, %{"form_type" => nil})
    {:ok, primary} = publish_site(s.operator, s.owner, s.org)
    {:ok, initial} = Publication.location_page(actor, org, other.id)

    host = URI.parse(primary.url).host
    first = "/" <> SiteAddresses.branch_path(org, s.branch.id)
    path = "/" <> SiteAddresses.branch_path(org, other.id)

    available = fn url, branch, trainer ->
      params = %{
        branch_id: branch.id,
        service_id: s.service.id,
        performer_id: trainer.id,
        date: to_string(s.day)
      }

      slots =
        get(site(host), url <> "/availability", params)
        |> json_response(200)
        |> get_in(["data", "slots"])

      assert [_ | _] = slots
      slots
    end

    preselection = fn ->
      form(site(host), path <> "?service_id=#{s.service.id}&performer_id=#{person.id}")[
        "preselection"
      ]
    end

    before_first = available.(first, s.branch, first_person)
    before_other = available.(path, other, person)
    selected = preselection.()

    assert selected == %{
             "branch_id" => other.id,
             "service_id" => s.service.id,
             "performer_id" => person.id
           }

    {:ok, local} =
      Publication.save_location_page(actor, org, other.id, initial.stamp, initial.values)

    assert %{host: ^host, path: ^path} = URI.parse(local.url)
    assert preselection.() == selected
    assert available.(first, s.branch, first_person) == before_first
    assert available.(path, other, person) == before_other
    assert form(site(host), path)["form_id"] == local.form
    assert form(site(host), first)["version"] == primary.version
    assert form(site(host), "/form")["version"] == primary.version
    attrs = booking(s, other, person)

    {:ok, closed} =
      Publication.save_location_page(actor, org, other.id, local.stamp, %{"visible" => "false"})

    assert closed.url == local.url
    refute closed.visible
    assert {:ok, ^closed} = Publication.location_page(actor, org, other.id)

    assert {:error, :stale} =
             Publication.save_location_page(actor, org, other.id, local.stamp, local.values)

    html = get(put_req_header(site(host), "accept", "text/html"), path) |> html_response(200)
    assert html =~ "Сейчас записаться нельзя"
    assert html =~ "Park"
    refute html =~ "Выбрать другую локацию"
    refute html =~ "Local trainer"

    for suffix <- [
          "",
          "/catalog",
          "?service_id=#{s.service.id}",
          "?performer_id=#{person.id}",
          "/availability?branch_id=#{other.id}&date=#{s.day}"
        ] do
      assert response(get(site(host), path <> suffix), 404)
    end

    refute response(get(site(host), "/form/catalog"), 200) =~ "Local trainer"
    assert response(book(site(host), path, attrs, "closed-direct"), 404)
    assert book(site(host), "/form", attrs, "closed-widget").status in [404, 422]
    assert Repo.aggregate(Booking, :count) == 0
    assert Repo.aggregate("booking_reservations", :count) == 0
    assert form(site(host), first)["version"] == primary.version
    {:ok, _} = Ritmica.Organizations.update_branch(actor, org, other.id, %{name: "Renamed"})

    {:ok, opened} =
      Publication.save_location_page(actor, org, other.id, closed.stamp, %{"visible" => "true"})

    assert opened.url == local.url
    assert preselection.() == selected
    assert available.(first, s.branch, first_person) == before_first
    assert available.(path, other, person) == before_other
    assert form(site(host), path)["form_id"] == local.form
    assert form(site(host), "/form")["version"] == primary.version
    assert response(book(site(host), "/form", attrs, "open-widget"), 200)
  end

  test "ambiguous exact pages keep named links and never select the lowest id" do
    s = studio("ambiguous-location")
    public!(s)
    performer(s)
    actor = s.owner.id
    org = s.org.id
    {:ok, _} = Publication.save_draft(actor, org, %{})
    {:ok, primary} = publish_site(s.operator, s.owner, s.org)
    host = URI.parse(primary.url).host
    direct = "/" <> SiteAddresses.branch_path(org, s.branch.id)

    [first, second] =
      for slug <- ["local-one", "local-two"] do
        {:ok, page} =
          Publication.create_form(actor, org, %{
            "type" => "classic",
            "name" => slug,
            "slug" => slug,
            "branch_ids" => [s.branch.id]
          })

        {:ok, _} = Publication.mark_ready(actor, org, page.id, 1, nil)
        {:ok, _} = Publication.publish(actor, org, page.id, 1, slug, nil)
        page.id
      end

    assert {:ok, %{status: :review}} = Publication.location_page(actor, org, s.branch.id)
    assert response(get(site(host), direct), 404)
    assert response(get(site(host), direct <> "/catalog"), 404)
    assert form(site(host), "/form")["version"] == primary.version
    assert form(site(host), "/f/local-one")["form_id"] == first
    assert form(site(host), "/f/local-two")["form_id"] == second
    assert {:ok, _} = Publication.set_primary(s.operator.id, org, second)
    assert form(site(host), direct)["form_id"] == second
  end

  test "a first exact page with no offers has a permanent path and keeps the global catalog" do
    s = studio("empty-local")
    public!(s)
    org = s.org.id
    actor = s.owner.id
    branch = s.branch.id
    {:ok, page} = Publication.location_page(actor, org, branch)
    assert page.reason == :missing_address
    {:ok, address} = SiteAddresses.claim(s.operator.id, org, :subdomain, s.org.slug)
    {:ok, _} = SiteAddresses.verify(s.operator.id, org, address.id)
    {:ok, _} = SiteAddresses.set_primary(s.operator.id, org, address.id)
    {:ok, opened} = Publication.save_location_page(actor, org, branch, page.stamp, page.values)
    assert opened.empty
    %{host: host, path: path} = URI.parse(opened.url)
    html = get(put_req_header(site(host), "accept", "text/html"), path) |> html_response(200)
    assert html =~ "Нет доступных услуг"

    {:ok, closed} =
      Publication.save_location_page(actor, org, branch, opened.stamp, %{"visible" => "false"})

    assert closed.url == opened.url
    assert Ritmica.Organizations.publication_company(org).catalog_public
    assert is_nil(Ritmica.Publication.PublishedForm.primary_form_id(org))

    assert get(put_req_header(site(host), "accept", "text/html"), path) |> html_response(200) =~
             "Сейчас записаться нельзя"
  end

  test "guest contact never opens an account or changes an existing customer" do
    s = studio("guest-local")
    public!(s)
    trainer = performer(s)
    shift(s, trainer)
    {page, ref, attrs} = location_checkout(s, trainer)
    %{host: host, path: path} = URI.parse(page.url)

    assert %{"available_login_methods" => ["guest"], "content" => %{"guest_only" => true}} =
             form(site(host), path)

    assert {:error, :not_found} = Ritmica.ClientLogin.begin(ref, %{})
    phone = s.customer.phone
    original = Repo.reload!(s.customer)

    for {field, value} <- [{"name", " "}, {"phone", phone}, {"phone", "123"}] do
      assert %{"error" => "invalid_input", "fields" => [^field]} =
               book(site(host), path, Map.put(attrs, field, value), "guest") |> json_response(422)
    end

    assert Repo.reload!(s.customer) == original
    assert Repo.aggregate(Booking, :count) == 0

    assert %{"data" => [id], "visits" => [_]} =
             book(site(host), path, attrs, "guest") |> json_response(200)

    assert %{status: :confirmed, attendance: :waiting, payment_hold: false} =
             visit = Repo.get!(Booking, id)

    assert visit.branch_id == s.branch.id and visit.performer_id == trainer.id
    assert is_nil(Repo.get!(Ritmica.Customers.Customer, visit.customer_id).account_id)
    assert {:error, :not_found} = Ritmica.PublicBooking.history(ref, phone)
    assert {:error, :not_found} = Ritmica.PublicBooking.cancel(ref, phone, "cancel", id, "test")

    assert {:error, :not_found} =
             Ritmica.PublicBooking.reschedule(ref, phone, "move", id, hd(attrs["requests"]))

    assert Repo.reload!(visit) == visit
  end

  test "hiding the service invalidates a signed guest start" do
    s = studio("guest-hidden")
    public!(s)
    trainer = performer(s)
    shift(s, trainer)
    {_, ref, attrs} = location_checkout(s, trainer)

    {:ok, _} =
      Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{booking_visible: false})

    assert {:error, _} = Ritmica.PublicBooking.book(ref, nil, "hidden", attrs)
    assert Repo.aggregate(Booking, :count) == 0
    assert Repo.aggregate("booking_reservations", :count) == 0
  end

  defp form(conn, path), do: get(conn, path) |> json_response(200) |> Map.fetch!("data")

  defp site(host), do: %{build_conn() | host: host, scheme: :https, port: 443}

  defp book(conn, path, attrs, key) do
    conn
    |> put_req_header("idempotency-key", key)
    |> post(path <> "/bookings", attrs)
  end

  defp booking(studio, branch, performer) do
    %{
      "name" => "Гость формы",
      "phone" => "+79991234568",
      "requests" => [
        %{
          "branch_id" => branch.id,
          "service_id" => studio.service.id,
          "performer_id" => performer.id,
          "starts_at" => DateTime.to_iso8601(moment(studio, ~T[10:00:00]))
        }
      ]
    }
  end
end

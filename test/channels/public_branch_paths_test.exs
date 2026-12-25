defmodule Ritmica.PublicBranchPathsTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo

  import Plug.Conn, only: [get_resp_header: 2, put_req_header: 3]
  import Phoenix.ConnTest
  import Ritmica.SchedulingFixtures

  @endpoint RitmicaWeb.Endpoint

  test "a company avatar refreshes under the same URL and the legacy catalog closes with online booking" do
    alias Ritmica.{Catalog, SiteAddresses}
    alias Ritmica.Organizations.OwnerSetup

    s = studio("avatar-refresh")
    org = s.org.id
    public!(s)
    performer(s)
    {:ok, _} = Ritmica.Publication.save_draft(s.owner.id, org, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)

    profile =
      Ritmica.Repo.get!(OwnerSetup, org)
      |> Ecto.Changeset.change(setup_owner_id: s.owner.id, setup_step: :complete)
      |> Ritmica.Repo.update!()

    host = s.org.slug <> "." <> SiteAddresses.public_domain()
    legacy_catalog = "/public/#{s.org.slug}/catalog"
    assert response(request(host, legacy_catalog), 200)

    light = File.read!("priv/static/brand/exports/png/ritmica-symbol-light-128.png")
    burgundy = File.read!("priv/static/brand/exports/png/ritmica-symbol-burgundy-128.png")

    put_logo = fn revision, logo ->
      OwnerSetup.update_profile(s.owner.id, org, revision, %{
        owner_kind: "individual",
        logo_data: logo
      })
    end

    assert {:ok, first_profile} = put_logo.(profile.setup_revision, light)
    avatar = page(host, "/form/catalog?view=catalog")["card"]["logo"]
    assert <<"RIFF", _::32, "WEBP", _::binary>> = ready = response(request(host, avatar), 200)
    assert response(request(host, avatar), 200) == ready
    revision = Catalog.public_revision(org)

    assert {:ok, second_profile} = put_logo.(first_profile.setup_revision, burgundy)
    assert Catalog.public_revision(org) == revision
    assert page(host, "/form/catalog?view=catalog")["card"]["logo"] == avatar

    assert <<"RIFF", _::32, "WEBP", _::binary>> =
             replacement = response(request(host, avatar), 200)

    refute replacement == ready

    assert {:ok, _} = put_logo.(second_profile.setup_revision, nil)
    assert response(request(host, avatar), 404)

    Ritmica.Repo.query!("UPDATE public.organizations SET enabled_blocks = '{}' WHERE id = $1", [
      org
    ])

    assert response(request(host, legacy_catalog), 404)
  end

  test "company languages override links and cached versions without changing offer terms" do
    alias Ritmica.{Catalog, Organizations, Publication, SiteAddresses}
    s = studio("language-scope")
    public!(s)
    person = performer(s, "Анна")
    org = s.org.id
    actor = s.owner.id
    patch = fn values -> %{"translations" => %{"en" => values}} end
    {:ok, _} = Publication.save_draft(actor, org, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)
    host = s.org.slug <> "." <> SiteAddresses.public_domain()
    path = "/form/catalog?view=catalog&lang=en"
    read = fn -> page(host, path) end

    assert {:error, _} =
             Organizations.set_booking_english(
               Ritmica.TestFixtures.account("Visitor").id,
               org,
               true
             )

    {:ok, _} =
      Catalog.update_service(actor, org, s.service.id, %{
        "public_name_en" => "Legacy",
        "public_description" => "Описание"
      })

    refute hd(read.()["catalog"]["items"])["name"] == "Legacy"
    {:ok, _} = Organizations.set_booking_english(actor, org, true)
    assert %{"name" => "Legacy", "terms" => terms} = hd(read.()["catalog"]["items"])
    {:ok, _} = Organizations.update_name(actor, org, patch.(%{"name" => "Company"}))
    {:ok, _} = Organizations.update_branch(actor, org, s.branch.id, patch.(%{"name" => "Center"}))

    {:ok, _} =
      Catalog.update_performer(
        actor,
        org,
        person.id,
        patch.(%{"name" => "Anna", "specialization" => "Coach"})
      )

    {:ok, category} =
      Catalog.create_category(
        actor,
        org,
        Map.put(patch.(%{"name" => "Fitness"}), "name", "Спорт")
      )

    {:ok, _} =
      Catalog.update_service(
        actor,
        org,
        s.service.id,
        Map.put(
          patch.(%{"public_name" => "Reformer", "preparation" => "Socks"}),
          "category_id",
          category.id
        )
      )

    assert %{
             "branch" => %{"name" => "Center"},
             "performers" => [%{"name" => "Anna"}],
             "catalog" => %{
               "items" => [
                 %{"name" => "Reformer", "terms" => ^terms, "category" => %{"name" => "Fitness"}}
               ]
             }
           } = page(host, path <> "&q=REFORMER")

    assert %{"service" => %{"public_description" => "Описание"}} =
             page(host, "/form/catalog?view=service&lang=en&service_id=#{s.service.id}")

    assert %{"name" => "Company"} = page(host, "/form/catalog?format=compact&lang=en")
    {:ok, _} = Organizations.set_booking_english(actor, org, false)
    refute read.()["branch"]["name"] == "Center"
    assert page(host, path <> "&q=reformer")["catalog"]["matched"] == 0
    {:ok, _} = Catalog.update_service(actor, org, s.service.id, %{"public_name" => "Тренировка"})
    {:ok, _} = Organizations.set_booking_english(actor, org, true)
    assert hd(read.()["catalog"]["items"])["name"] == "Reformer"

    {:ok, service} =
      Catalog.update_service(actor, org, s.service.id, patch.(%{"public_name" => ""}))

    assert hd(read.()["catalog"]["items"])["name"] == "Тренировка"
    assert service.translations["en"]["preparation"] == "Socks"
    assert service.translations["ru"]["public_name"] == "Тренировка"

    for {lang, field} <- [{"ru", "Русский"}, {"en", "English"}] do
      rich =
        "tiptap:" <>
          Jason.encode!(%{
            type: "doc",
            content: [
              %{
                type: "paragraph",
                content: [
                  %{
                    type: "text",
                    text: field <> "<script>",
                    marks: [
                      %{type: "bold"},
                      %{type: "link", attrs: %{href: "javascript:alert(1)"}}
                    ]
                  }
                ]
              }
            ]
          })

      attrs = %{"public_description_html" => rich}

      {:ok, _} =
        Catalog.update_service(
          actor,
          org,
          s.service.id,
          if(lang == "ru", do: attrs, else: patch.(attrs))
        )

      details =
        page(
          host,
          "/form/catalog?detail=service&id=#{s.service.id}&branch_id=#{s.branch.id}&lang=#{lang}"
        )

      assert details["description_html"] =~ "<strong>#{field}&lt;script&gt;</strong>"
      refute details["description_html"] =~ "javascript:"
    end

    for input <- [
          %{"de" => %{}},
          %{"en" => %{"price" => ""}},
          %{"en" => %{"public_name" => String.duplicate("x", 161)}},
          %{"en" => %{"public_description_html" => "tiptap:bad"}}
        ] do
      assert {:error, _} =
               Catalog.update_service(actor, org, s.service.id, %{"translations" => input})
    end
  end

  test "root keeps branch choice, direct paths pin one branch, and closed paths stay known" do
    alias Ritmica.{Publication, SiteAddresses}

    studio = studio("branch-paths")
    public!(studio)
    trainer = performer(studio)
    assert {:ok, _} = Publication.save_draft(studio.owner.id, studio.org.id, %{})
    assert {:ok, _} = publish_site(studio.operator, studio.owner, studio.org)

    host = studio.org.slug <> "." <> SiteAddresses.public_domain()
    paths = SiteAddresses.branch_paths_for(studio.org.id)
    assert Enum.map(paths, & &1.branch_id) == [studio.branch.id]

    root = request(host, "/") |> json_response(200)
    assert root["data"]["preselection"]["branch_id"] == studio.branch.id
    assert root["data"]["business_mode"] == "pro"

    second = add_branch(studio, "Downtown")
    offer(studio, trainer, second)

    assert {:ok, expanded} =
             Publication.save_draft(
               studio.owner.id,
               studio.org.id,
               %{"branch_ids" => [studio.branch.id, second.id]},
               1
             )

    assert {:ok, _} = Publication.mark_ready(studio.owner.id, studio.org.id, expanded.revision)

    assert {:ok, _} =
             Publication.publish(
               studio.operator.id,
               studio.org.id,
               expanded.revision,
               "branch-paths:expand"
             )

    paths = SiteAddresses.branch_paths_for(studio.org.id)
    assert Enum.map(paths, & &1.branch_id) == Enum.sort([studio.branch.id, second.id])

    root = request(host, "/") |> json_response(200)
    old_version = root["data"]["version"]
    assert is_nil(root["data"]["preselection"]["branch_id"])

    branch_ids =
      root["data"]["catalog"]["offerings"]
      |> Enum.map(& &1["branch"]["id"])
      |> Enum.uniq()

    assert Enum.sort(branch_ids) == Enum.sort([studio.branch.id, second.id])

    path = hd(paths).path
    branch_id = hd(paths).branch_id
    direct = request(host, "/#{path}") |> json_response(200)
    assert direct["data"]["preselection"]["branch_id"] == branch_id
    assert direct["data"]["catalog"]["offerings"] != []

    other_branch = if branch_id == studio.branch.id, do: second.id, else: studio.branch.id

    mismatched =
      request(
        host,
        "/#{path}/availability?date=#{studio.day}&branch_id=#{other_branch}&service_id=#{studio.service.id}&performer_id=any"
      )

    assert json_response(mismatched, 422)["error"] == "invalid_selection"

    unknown = request(host, "/not-a-known-location")
    assert json_response(unknown, 404)["error"] == "not_found"

    assert {:ok, narrowed} =
             Publication.save_draft(
               studio.owner.id,
               studio.org.id,
               %{"branch_ids" => [studio.branch.id]},
               expanded.revision
             )

    assert {:ok, _} = Publication.mark_ready(studio.owner.id, studio.org.id, narrowed.revision)

    assert {:ok, _} =
             Publication.publish(
               studio.operator.id,
               studio.org.id,
               narrowed.revision,
               "branch-paths:narrow"
             )

    assert Enum.map(SiteAddresses.branch_paths_for(studio.org.id), & &1.branch_id) ==
             [studio.branch.id]

    closed_path = Enum.find(paths, &(&1.branch_id == second.id)).path
    closed_branch = request(host, "/#{closed_path}") |> json_response(404)
    assert closed_branch["error"] == "branch_closed"

    assert response(request(host, "/#{closed_path}/catalog?version=#{old_version}"), 404)
    current = json_response(request(host, "/?version=#{old_version}"), 200)["data"]
    refute current["version"] == old_version
    assert Enum.all?(current["catalog"]["offerings"], &(&1["branch"]["id"] == studio.branch.id))

    closed_with_alternative =
      build_conn()
      |> Map.put(:host, host)
      |> put_req_header("accept", "text/html")
      |> get("/#{closed_path}")

    assert html_response(closed_with_alternative, 200) =~ ~s(href="/" class="booking-button")
    assert html_response(closed_with_alternative, 200) =~ ~s(name="viewport")

    assert {:ok, _} = Publication.unpublish(studio.owner.id, studio.org.id)

    closed =
      build_conn()
      |> Map.put(:host, host)
      |> put_req_header("accept", "text/html")
      |> get("/#{closed_path}")

    assert html_response(closed, 200) =~ "не принимает новые записи"
    refute html_response(closed, 200) =~ "Выбрать другую локацию"

    assert {:error, :not_found} =
             SiteAddresses.resolve_branch_path(studio.org.id, "not-a-known-location")
  end

  test "panel is reserved for new location paths and old published links still work" do
    alias Ritmica.{Publication, Repo, SiteAddresses}

    refute SiteAddresses.branch_path_changeset("panel").valid?
    studio = studio("legacy-panel-path")
    public!(studio)
    performer(studio)
    assert {:ok, _} = Publication.save_draft(studio.owner.id, studio.org.id, %{})
    assert {:ok, _} = publish_site(studio.operator, studio.owner, studio.org)

    # Simulate an existing published location address valid before the new panel route.
    assert %{num_rows: 1} =
             Repo.query!(
               "UPDATE platform.organization_branch_paths SET path = 'panel' WHERE organization_id = $1 AND branch_id = $2",
               [studio.org.id, studio.branch.id]
             )

    assert SiteAddresses.branch_path(studio.org.id, studio.branch.id) == "panel"

    host = studio.org.slug <> "." <> SiteAddresses.public_domain()
    result = request(host, "/panel") |> json_response(200)
    assert result["data"]["preselection"]["branch_id"] == studio.branch.id
    assert response(request(host, "/panel/sign-in"), 404)
    assert response(request(host, "/_ritmica_public_location/panel"), 404)
  end

  test "a branch path isolates the full payload, compact catalog, photos and live visibility" do
    alias Ritmica.{Catalog, Organizations, Publication, SiteAddresses}
    s = studio("isolated-path")
    public!(s)
    shared = performer(s)
    populate_location(s, shared)
    second = add_branch(s, "Neighbor-only")
    offer(s, shared, second)
    {:ok, category} = Catalog.create_category(s.owner.id, s.org.id, %{name: "Neighbor-category"})

    {:ok, service} =
      Catalog.create_service(s.owner.id, s.org.id, %{
        name: "Neighbor-service",
        duration_minutes: 45,
        category_id: category.id
      })

    neighbor = performer(%{s | service: service}, "Neighbor-staff", second)

    photo =
      "data:image/webp;base64," <>
        Base.encode64(File.read!("scripts/demo_assets/sorella/team/01.webp"))

    {:ok, _} = Catalog.update_performer(s.owner.id, s.org.id, neighbor.id, %{photo_data: photo})

    scenario =
      Ritmica.Publication.IndividualScenario.defaults()
      |> Map.put("excluded_any_by_branch", %{to_string(second.id) => [neighbor.id]})
      |> Map.put("excluded_any_ids", [neighbor.id])

    {:ok, _} =
      Publication.save_draft(s.owner.id, s.org.id, %{
        "form_type" => "custom",
        "individual" => scenario,
        "branch_ids" => [s.branch.id, second.id]
      })

    {:ok, live} = publish_site(s.operator, s.owner, s.org)
    host = s.org.slug <> "." <> SiteAddresses.public_domain()
    first = "/" <> SiteAddresses.branch_path(s.org.id, s.branch.id)
    other = "/" <> SiteAddresses.branch_path(s.org.id, second.id)

    html =
      build_conn()
      |> Map.put(:host, host)
      |> put_req_header("accept", "text/html")
      |> get(first)
      |> html_response(200)

    refute html =~ "Neighbor-"

    for suffix <- ["", "/catalog", "/catalog?format=compact", "/catalog?branch_id=#{second.id}"] do
      refute response(request(host, first <> suffix), 200) =~ "Neighbor-"
    end

    data = json_response(request(host, first), 200)["data"]
    assert page(host, first <> "?view=catalog")["catalog"]["total"] == 19

    for query <- [
          "profile&performer_id=#{neighbor.id}",
          "gallery&performer_id=#{neighbor.id}",
          "service&service_id=#{service.id}",
          "catalog&branch_id=#{second.id}",
          "book&performer_id=any"
        ] do
      assert response(request(host, first <> "?view=" <> query), 404)
    end

    offers = data["catalog"]["offerings"]
    assert length(Enum.uniq_by(offers, & &1["service"]["id"])) == 19
    assert length(Enum.uniq_by(offers, & &1["performer"]["id"])) == 4
    assert data["content"]["individual"]["excluded_any_by_branch"] == %{}
    assert data["content"]["individual"]["excluded_any_ids"] == []
    assert data["content"]["branch_ids"] == [s.branch.id]
    {:ok, plan} = Publication.plan_legacy_transition(s.operator.id, s.org.id)
    assert [entry] = plan.forms
    assert entry.source_version == live.version
    assert entry.source_scope["branch_ids"] == [s.branch.id, second.id]
    assert entry.individual_scope["excluded_any_ids"] == [neighbor.id]
    assert entry.permanent_path == "/public/#{s.org.slug}/form"
    assert entry.widget_origins == []
    photo_path = "/staff-photo?id=#{neighbor.id}&branch_id=#{second.id}&version=#{live.version}"
    assert <<"RIFF", _::binary>> = response(request(host, other <> photo_path), 200)
    assert response(request(host, first <> photo_path), 404) == ""

    assert response(
             request(host, first <> "/staff-photo?id=#{neighbor.id}&branch_id=#{s.branch.id}"),
             404
           ) == ""

    {:ok, _} =
      Organizations.update_branch(s.owner.id, s.org.id, second.id, %{booking_visible: false})

    for suffix <- [
          "",
          "/catalog",
          photo_path,
          "/availability?date=#{s.day}&branch_id=#{second.id}"
        ] do
      assert response(request(host, other <> suffix), 404)
    end

    refute response(request(host, "/"), 200) =~ "Neighbor-"
  end

  test "map preview follows the confirmed point and is served only for a public address" do
    alias Ritmica.{Organizations, Publication, SiteAddresses}
    s = studio("booking-map-preview", :master)
    public!(s)
    performer(s)

    encoded = "UklGRi4AAABXRUJQVlA4TCEAAAAvf8JZAAfQ//73v/8BIUHi//FWIvqf8Z///Oc///nP/wsA"
    point = %{"address" => "Main Street", "lat" => 55.1, "lon" => 37.2, "confirmed" => true}
    save = &Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, &1)

    assert {:ok, _} = save.(%{address: "Main Street", map_point: point})
    assert {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
    assert {:ok, _} = publish_site(s.operator, s.owner, s.org)

    host = s.org.slug <> "." <> SiteAddresses.public_domain()
    view = "/form/catalog?view=catalog"
    assert page(host, view)["branch"]["map_preview_url"] == nil

    assert {:ok, _} = save.(%{map_preview: "data:image/webp;base64," <> encoded})
    url = page(host, view)["branch"]["map_preview_url"]
    assert url == "/form/map-preview?branch_id=#{s.branch.id}"

    assert {:ok, _} = save.(%{description: "Updated business description"})
    image = request(host, url)
    assert response(image, 200) == Base.decode64!(encoded)
    assert Phoenix.ConnTest.response_content_type(image, :webp) =~ "image/webp"
    assert Plug.Conn.get_resp_header(image, "cache-control") == ["no-store"]
    assert response(request(host, "/form/map-preview?branch_id=#{s.branch.id + 100}"), 404) == ""

    assert {:ok, _} = save.(%{map_point: Map.put(point, "lon", 37.3)})
    assert page(host, view)["branch"]["map_preview_url"] == nil
    assert response(request(host, url), 404) == ""

    assert {:ok, _} =
             save.(%{map_point: point, map_preview: "data:image/webp;base64," <> encoded})

    assert {:ok, hidden} =
             Publication.save_draft(s.owner.id, s.org.id, %{"address_visible" => false})

    assert {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, hidden.revision)

    assert {:ok, _} =
             Publication.publish(s.operator.id, s.org.id, hidden.revision, "hide-booking-map")

    assert page(host, view)["branch"]["map_preview_url"] == nil
    assert response(request(host, url), 404) == ""
  end

  test "map preview transfers to private storage without exposing stale versions or redirecting" do
    alias Ritmica.{Media, Organizations, Publication, SiteAddresses, TestMediaStorage}
    alias Ritmica.Organizations.{Directory, MapPreviewJob}

    real_storage? = System.get_env("RITMICA_MAP_PREVIEW_REAL_S3") == "1"

    if real_storage? do
      assert :ok = Ritmica.Media.S3.ensure_bucket()
    else
      previous = Application.get_env(:ritmica, :media_storage)
      start_supervised!(TestMediaStorage)
      Application.put_env(:ritmica, :media_storage, TestMediaStorage)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:ritmica, :media_storage, previous),
          else: Application.delete_env(:ritmica, :media_storage)
      end)
    end

    s = provisioned_studio("stored-map-preview", :master)
    public!(s)
    performer(s)

    encoded =
      "UklGRk4AAABXRUJQVlA4TEEAAAAv/8SzAAfQ//73v/8BBW3bMOUPvzuO6H+G//znP//5z3/+85///Oc///nPf/7zn//85z//+c9//vOf//znP/+rAQA="

    bytes = Base.decode64!(encoded)
    data_url = "data:image/webp;base64," <> encoded
    assert Media.decode_map_preview(data_url) == bytes

    point = %{"address" => "Main Street", "lat" => 55.1, "lon" => 37.2, "confirmed" => true}
    save = &Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, &1)
    assert {:ok, _} = save.(%{address: "Main Street", map_point: point, map_preview: data_url})
    assert {:ok, draft} = Publication.save_draft(s.owner.id, s.org.id, %{})

    permanent =
      SiteAddresses.permanent(s.org.id)
      |> Ecto.Changeset.change(dns: :verified, https: :verified, verified_at: DateTime.utc_now())
      |> Repo.update!()

    assert {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, draft.revision)
    assert {:ok, _} = Publication.publish(s.operator.id, s.org.id, draft.revision, "stored-map")

    host = permanent.host
    preview_path = "/" <> SiteAddresses.branch_path(s.org.id, s.branch.id) <> "/map-preview"
    path = preview_path <> "?branch_id=#{s.branch.id}"
    assert response(request(host, path), 200) == bytes

    assert [upload] = all_enqueued(worker: MapPreviewJob, args: %{action: "upload"})
    ref = {s.org.id, s.branch.id, upload.args["version"]}

    if !real_storage? do
      TestMediaStorage.intercept_bounded_requests(fn
        :put, timeout, _ when timeout <= 2_500 -> {:error, :storage_unavailable}
        _, _, perform -> perform.()
      end)

      assert {:error, :storage_unavailable} = MapPreviewJob.perform(upload)
      assert {:ok, %{webp: ^bytes}} = Directory.pending_map_preview(ref)
      assert response(request(host, path), 200) == bytes
      TestMediaStorage.intercept_bounded_requests(fn _, _, perform -> perform.() end)
    end

    assert :ok = MapPreviewJob.perform(upload)
    assert {:ok, %{webp: nil}} = Directory.pending_map_preview(ref)
    assert {:ok, ^bytes} = Media.read_map_preview(ref)
    image = request(host, path)
    assert response(image, 200) == bytes
    assert get_resp_header(image, "location") == []
    assert response(request(host, preview_path <> "?branch_id=#{s.branch.id + 100}"), 404) == ""

    shifted = Map.put(point, "lon", 37.3)

    if !real_storage? do
      TestMediaStorage.intercept_bounded_requests(fn
        :get, _, perform ->
          result = perform.()
          assert {:ok, _} = save.(%{map_point: shifted})
          result

        _, _, perform ->
          perform.()
      end)
    else
      assert {:ok, _} = save.(%{map_point: shifted})
    end

    assert response(request(host, path), 404) == ""
    assert {:ok, nil} = Directory.pending_map_preview(ref)
    assert [delete] = all_enqueued(worker: MapPreviewJob, args: %{action: "delete"})
    assert :ok = MapPreviewJob.perform(delete)

    if !real_storage?,
      do: TestMediaStorage.intercept_bounded_requests(fn _, _, perform -> perform.() end)

    assert {:error, :not_found} = Media.read_map_preview(ref)
    assert :ok = MapPreviewJob.perform(upload)
    assert {:error, :not_found} = Media.read_map_preview(ref)

    if !real_storage? do
      assert {:ok, _} = save.(%{map_point: point, map_preview: data_url})
      uploads = all_enqueued(worker: MapPreviewJob, args: %{action: "upload"})
      next = Enum.find(uploads, &(&1.args["version"] != upload.args["version"]))
      next_ref = {s.org.id, s.branch.id, next.args["version"]}

      TestMediaStorage.intercept_bounded_requests(fn
        :put, _, perform ->
          assert :ok = perform.()
          assert {:ok, _} = save.(%{map_point: shifted})
          :ok

        _, _, perform ->
          perform.()
      end)

      assert :ok = MapPreviewJob.perform(next)
      assert {:ok, nil} = Directory.pending_map_preview(next_ref)
      assert {:error, :not_found} = Media.read_map_preview(next_ref)
      assert response(request(host, path), 404) == ""
    end
  end

  test "master profile and hidden address apply to the page and catalog" do
    alias Ritmica.{Catalog, Organizations, Publication, SiteAddresses}
    s = studio("master-hidden", :master)
    public!(s)
    person = performer(s)

    {:ok, service} =
      Catalog.create_service(s.owner.id, s.org.id, %{
        name: "Second",
        duration_minutes: 45,
        category_id: s.service.category_id
      })

    offer(%{s | service: service}, person, s.branch)

    photo =
      "data:image/png;base64," <>
        Base.encode64(File.read!("priv/static/brand/exports/png/ritmica-symbol-light-128.png"))

    {:ok, %{media: [visible_photo, directions_photo], works: works}} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        address: "Secret-street",
        map_point: %{
          "address" => "Secret-street",
          "lat" => 55.12345,
          "lon" => 37.12345,
          "confirmed" => true
        },
        landmarks: "Secret-place",
        directions: "Secret-door",
        map_url: "https://yandex.ru/maps/?text=Secret-map",
        media: [%{"data" => photo}, %{"data" => photo, "purpose" => "directions"}],
        works: %{to_string(person.id) => [%{"data" => photo}]}
      })

    scenario =
      Map.put(Ritmica.Publication.IndividualScenario.defaults(), "branch_locations", %{
        to_string(s.branch.id) => %{"lat" => 55.12345, "lon" => 37.12345}
      })

    {:ok, _} =
      Publication.save_draft(s.owner.id, s.org.id, %{
        "form_type" => "custom",
        "individual" => scenario,
        "address_visible" => false
      })

    {:ok, _} = publish_site(s.operator, s.owner, s.org)
    host = s.org.slug <> "." <> SiteAddresses.public_domain()
    data = json_response(request(host, "/"), 200)["data"]
    assert data["business_mode"] == "master"
    assert length(data["catalog"]["offerings"]) == 2
    detail = page(host, "/?view=service&service_id=#{service.id}")
    assert detail["branch"]["map_point"] == nil
    assert detail["performer_id"] == person.id
    assert detail["performers"] == []
    assert response(request(host, "/?view=profile&performer_id=#{person.id}"), 404)
    assert data["locations"] == %{}
    [image] = page(host, "/?view=catalog")["branch"]["media"]
    assert image["id"] == visible_photo["id"]
    assert <<"RIFF", _::32, "WEBP", _::binary>> = response(request(host, image["data"]), 200)

    hidden_photo = String.replace(image["data"], visible_photo["id"], directions_photo["id"])
    assert response(request(host, hidden_photo), 404)

    [portfolio] = works[to_string(person.id)]

    work_query =
      URI.encode_query(%{
        branch_id: s.branch.id,
        performer_id: person.id,
        photo: portfolio["id"],
        kind: "work",
        size: 720
      })

    assert response(request(host, "/_ritmica_gallery_photo?" <> work_query), 404)

    html =
      build_conn()
      |> Map.put(:host, host)
      |> put_req_header("accept", "text/html")
      |> get("/")
      |> html_response(200)

    refute html =~ "Secret-"
    refute html =~ "55.12345"

    for path <- [
          "/",
          "/form/catalog",
          "/form/catalog?format=compact",
          "/public/#{s.org.slug}/catalog"
        ] do
      body = response(request(host, path), 200)
      refute body =~ "Secret-"
      refute body =~ "55.12345"
    end
  end

  defp populate_location(s, shared) do
    alias Ritmica.Catalog
    {:ok, category} = Catalog.create_category(s.owner.id, s.org.id, %{name: "Additional"})

    for n <- 1..3 do
      person = performer(s, "Trainer #{n}")

      {:ok, _} =
        Catalog.update_performer(s.owner.id, s.org.id, person.id, %{
          public_description: String.duplicate("Description ", n * 3)
        })
    end

    for n <- 2..19 do
      {:ok, service} =
        Catalog.create_service(s.owner.id, s.org.id, %{
          name: "Service #{n}",
          duration_minutes: 30,
          category_id: category.id
        })

      offer(%{s | service: service}, shared, s.branch)
    end
  end

  test "catalog filters the full ordered set before paging, keeping distinct IDs" do
    alias Ritmica.{Catalog, Publication, SiteAddresses}
    s = studio("catalog-pages")
    public!(s)
    person = performer(s)
    populate_location(s, person)

    ids =
      for n <- 1..50 do
        {:ok, item} =
          Catalog.create_service(s.owner.id, s.org.id, %{
            name: "Услуга #{rem(n, 25)}",
            duration_minutes: 30
          })

        offer(%{s | service: item}, person, s.branch)
        item.id
      end

    {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)
    host = s.org.slug <> "." <> SiteAddresses.public_domain()
    path = "/form/catalog?view=catalog"
    read = fn suffix -> page(host, path <> suffix)["catalog"] end
    assert %{"total" => 69, "matched" => 69, "remaining" => 57} = all = read.("")
    assert %{"id" => "none", "name" => "Без категории"} in all["categories"]
    filter = "&category_id=none&q=" <> URI.encode("УСЛУГА")
    pages = for offset <- [0, 12, 24, 36, 48], do: read.(filter <> "&offset=#{offset}")
    first = hd(hd(pages)["items"])
    detail = page(host, "/form/catalog?view=service&service_id=#{first["id"]}")
    assert [staff] = detail["performers"]
    assert staff["terms"] == first["terms"]
    assert staff["conditions"]["max_minutes"] == first["conditions"]["max_minutes"]

    assert Enum.map(pages, & &1["remaining"]) == [38, 26, 14, 2, 0]
    assert Enum.all?(pages, &(&1["matched"] == 50))
    assert Enum.flat_map(pages, fn p -> Enum.map(p["items"], & &1["id"]) end) == ids
    assert read.(filter <> "%201")["matched"] == 22
    assert read.("&category_id=none&q=Service")["matched"] == 0
    assert read.("&category_id=&q=") == all
  end

  test "global switches intersect local assignments, service galleries and separate portfolios" do
    alias Ritmica.{Catalog, Organizations, Publication, SiteAddresses}
    s = studio("global-switches")
    public!(s)
    owner = s.owner.id
    org = s.org.id
    a = performer(s)
    second = add_branch(s, "Park")
    offer(s, a, second)
    b = performer(s, "Maria", second)

    data =
      "data:image/png;base64," <>
        Base.encode64(File.read!("priv/static/brand/exports/png/ritmica-symbol-light-128.png"))

    photo = %{"data" => data}
    {:ok, _} = Catalog.update_service(owner, org, s.service.id, %{gallery: [photo, photo]})

    for visible <- [true, false] do
      {:ok, item} =
        Catalog.create_service(owner, org, %{
          name: "Extra #{visible}",
          duration_minutes: 30,
          gallery: [photo],
          booking_visible: visible
        })

      offer(%{s | service: item}, a, s.branch)
    end

    for branch <- [s.branch, second] do
      {:ok, _} =
        Organizations.update_branch(owner, org, branch.id, %{works: %{to_string(a.id) => [photo]}})
    end

    {:ok, _} =
      Publication.save_draft(owner, org, %{
        "form_type" => "custom",
        "individual" => Ritmica.Publication.IndividualScenario.defaults(),
        "branch_ids" => [s.branch.id, second.id]
      })

    {:ok, _} = publish_site(s.operator, s.owner, s.org)
    host = s.org.slug <> "." <> SiteAddresses.public_domain()
    first = "/" <> SiteAddresses.branch_path(org, s.branch.id)
    park = "/" <> SiteAddresses.branch_path(org, second.id)
    gallery = "?view=gallery&performer_id=#{a.id}"
    assert [one, two, three] = page(host, first <> "?view=gallery")["works"]
    assert one["service"]["name"] == "Pilates"
    {:ok, _} = Organizations.set_booking_english(owner, org, true)

    {:ok, _} =
      Catalog.update_service(owner, org, s.service.id, %{
        "translations" => %{"en" => %{"public_name" => "Mat class"}}
      })

    for location <- [first, park] do
      translated = page(host, location <> "?view=gallery&lang=en")["works"]
      assert hd(translated)["service"]["name"] == "Mat class"
      assert hd(translated)["service"]["id"] == s.service.id
    end

    assert one["service"] == two["service"]
    assert one["id"] != two["id"]
    assert three["service"]["name"] == "Extra true"

    assert one["service"]["conditions"]["prices"] == [
             %{"currency" => "RUB", "kind" => "from", "price_minor" => 150_000}
           ]

    refute one["original"]
    assert one["data"] =~ "/gallery-photo?"
    assert one["thumb"] =~ "size=320"
    assert one["large"] =~ "size=1920"
    detail = page(host, first <> "?view=service&service_id=#{s.service.id}")
    assert hd(detail["service"]["gallery"])["large"] == one["large"]

    for path <- [one["thumb"], one["data"], one["large"]] do
      image = request(host, path)
      assert <<"RIFF", _::32, "WEBP", _::binary>> = response(image, 200)
      assert get_resp_header(image, "cache-control") == ["no-store"]
    end

    assert response(
             request(host, String.replace(one["large"], "size=1920", "size=original")),
             404
           )

    assert [left] = page(host, first <> gallery)["works"]
    assert [right] = page(host, park <> gallery)["works"]
    assert left["id"] != right["id"]
    assert <<"RIFF", _::32, "WEBP", _::binary>> = response(request(host, left["large"]), 200)
    assert response(request(host, String.replace_prefix(left["large"], first, park)), 404)
    assert {:ok, _} = Catalog.update_performer(owner, org, a.id, %{booking_visible: false})
    assert response(request(host, left["large"]), 404)

    for path <- [first, park] do
      assert response(request(host, path <> gallery), 404)
      assert response(request(host, path <> "?view=profile&performer_id=#{a.id}"), 404)
    end

    assert [%{"id" => id}] = page(host, park <> "?view=catalog")["performers"]
    assert id == b.id
    assert {:ok, _} = Catalog.update_performer(owner, org, a.id, %{booking_visible: true})
    assert {:ok, _} = Catalog.update_service(owner, org, s.service.id, %{booking_visible: false})
    assert [^three] = page(host, first <> "?view=gallery")["works"]
    assert response(request(host, one["large"]), 404)

    for path <- [first, park] do
      assert response(request(host, path <> "?view=book&service_id=#{s.service.id}"), 404)
    end

    assert {:ok, _} = Catalog.update_service(owner, org, s.service.id, %{booking_visible: true})

    assert {:ok, plan} =
             Catalog.preview_assignments(owner, org, :performer, a.id, [second.id], :any)

    assert {:ok, _} =
             Catalog.replace_assignments(
               owner,
               org,
               :performer,
               a.id,
               [second.id],
               :any,
               plan.token
             )

    assert response(request(host, first <> gallery), 404)
    assert [^right] = page(host, park <> gallery)["works"]
  end

  test "direct views revalidate pairs and distinguish explicit booking from automatic assignment" do
    alias Ritmica.{Catalog, Publication, SiteAddresses}
    s = studio("catalog-links")
    public!(s)
    a = performer(s)
    b = performer(s, "Second")
    offer(s, b, s.branch, %{price_minor: 0, duration_minutes: 90, public: true})

    {:ok, group} =
      Catalog.create_service(s.owner.id, s.org.id, %{
        name: "Group",
        duration_minutes: 30,
        service_type: "group",
        capacity: 3
      })

    empty = performer(%{s | service: group}, "Group only")

    scenario =
      Map.put(Ritmica.Publication.IndividualScenario.defaults(), "excluded_any_ids", [b.id])

    {:ok, _} =
      Publication.save_draft(s.owner.id, s.org.id, %{
        "form_type" => "custom",
        "individual" => scenario
      })

    {:ok, _} = publish_site(s.operator, s.owner, s.org)
    host = s.org.slug <> "." <> SiteAddresses.public_domain()

    for view <- ["profile", "book"] do
      assert page(host, "/?view=#{view}&performer_id=#{empty.id}")["destination"] == "unavailable"
    end

    assert page(host, "/?view=book&performer_id=#{b.id}")["destination"] == "choose_service"
    assert page(host, "/?view=gallery&performer_id=#{b.id}")["works"] == []

    data =
      "data:image/png;base64," <>
        Base.encode64(File.read!("priv/static/brand/exports/png/ritmica-symbol-light-128.png"))

    save = &Ritmica.Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{works: &1})
    key = to_string(b.id)
    assert {:error, :forbidden} = save.(%{"-1" => [%{"data" => data}]})
    assert {:ok, _} = save.(%{key => [%{"data" => data}]})
    assert [work] = page(host, "/?view=gallery&performer_id=#{b.id}")["works"]
    refute work["original"]
    assert {:error, _} = save.(%{key => List.duplicate(%{"id" => work["id"]}, 13)})
    assert {:error, _} = save.(%{to_string(a.id) => [%{"id" => work["id"]}]})

    assert {:error, _} =
             Ritmica.Organizations.update_branch(account().id, s.org.id, s.branch.id, %{
               works: %{key => []}
             })

    assert [] == page(host, "/?view=gallery")["works"]
    assert [] == page(host, "/?view=gallery&performer_id=#{a.id}")["works"]
    assert {:ok, _} = save.(%{"location" => [%{"from" => key, "id" => work["id"]}]})
    assert {:ok, _} = save.(%{key => []})
    assert [] == page(host, "/?view=gallery&performer_id=#{b.id}")["works"]
    assert [] = page(host, "/?view=gallery")["works"]
    service = "&service_id=#{s.service.id}"
    pair = service <> "&performer_id=#{b.id}"
    detail = page(host, "/?view=service" <> service)
    assert detail["performer_count"] == 2
    assert detail["destination"] == "service"
    assert detail["service"]["conditions"]["max_minutes"] == 90
    assert detail["service"]["conditions"]["min_minutes"] == s.service.duration_minutes
    assert Enum.find(detail["performers"], & &1["any_allowed"])["id"] == a.id
    selected = page(host, "/?view=profile" <> pair)
    assert selected["performer_count"] == 1

    assert Enum.find(detail["performers"], &(&1["id"] == b.id))["terms"] ==
             selected["service"]["terms"]

    assert page(host, "/?view=service" <> pair)["service"] == selected["service"]

    assert [%{"kind" => "exact", "price_minor" => 150_000}] =
             page(host, "/?view=service" <> service <> "&performer_id=#{a.id}")["service"][
               "conditions"
             ]["prices"]

    refute selected["profile"]["any_allowed"]
    assert [%{"kind" => "free"}] = selected["service"]["conditions"]["prices"]
    url = "/?view=book" <> pair <> "&terms=" <> selected["service"]["terms"]
    assert page(host, url)["destination"] == "calendar"
    offer(s, b, s.branch, %{price_minor: 100, public: true})
    assert page(host, url)["destination"] == "confirm_terms"
    offer(s, b, s.branch, %{price_minor: 100, public: false})
    assert response(request(host, url), 404)
    assert response(request(host, "/?view=gallery&performer_id=#{b.id}"), 404)
    assert [] == page(host, "/?view=gallery")["works"]
    remaining = page(host, "/?view=service" <> service)
    assert remaining["performer_count"] == 1

    assert [%{"kind" => "from", "price_minor" => 150_000}] =
             remaining["service"]["conditions"]["prices"]

    assert Ritmica.Repo.aggregate(Ritmica.Scheduling.Booking, :count) == 0
  end

  test "missing price stays unknown and a sole excluded performer requires explicit selection" do
    offer = %{
      branch: %{id: 1, name: "Studio"},
      performer: %{id: 2, name: "Trainer"},
      service: %{
        id: 3,
        name: "Service",
        public_name: nil,
        service_type: "individual",
        gallery: [],
        public_description: nil,
        public_description_html: nil
      },
      category: nil,
      duration_minutes: 30,
      price_minor: nil,
      currency: "RUB"
    }

    content = %{
      "form_type" => "custom",
      "individual" => %{"excluded_any_by_branch" => %{"1" => [2]}}
    }

    assert {:ok, page} =
             Ritmica.Publication.BookingCatalog.resolve(%{offerings: [offer]}, content, :pro, %{
               "view" => "book",
               "service_id" => "3"
             })

    assert page.destination == "choose_performer"
    assert [%{kind: "unknown", price_minor: nil}] = page.service.conditions.prices
  end

  defp page(host, path), do: json_response(request(host, path), 200)["data"]

  defp request(host, path) do
    build_conn()
    |> Map.put(:host, host)
    |> get(path)
  end
end

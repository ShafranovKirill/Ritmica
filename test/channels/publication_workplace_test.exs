defmodule Ritmica.PublicationWorkplaceTest do
  use Ritmica.DataCase, async: false
  import Plug.Conn, only: [put_req_header: 3, get_resp_header: 2]
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2, work_conn: 3]

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  describe "reviewed publication" do
    alias Ritmica.{Publication, SiteAddresses}
    alias RitmicaWeb.SiteLive.SiteReview
    import Ecto.Query, only: [from: 2]

    setup do
      s = studio("reviewed")
      public!(s)
      actor = s.owner.id
      org = s.org.id
      {:ok, _} = Publication.save_draft(actor, org, %{})
      {:ok, _} = publish_site(s.operator, s.owner, s.org)
      {:ok, page} = Publication.save_draft(actor, org, %{"theme" => %{"name" => "Next"}}, 1)
      %{s: s, actor: actor, org: org, review: %{org: org, page: page, key: "review", revision: 2}}
    end

    test "retry keeps the released URL and version but repeats readiness", c do
      %{actor: a, org: o, review: r} = c
      before = state(o)
      assert {:ok, live} = SiteReview.publish(r, a, o, 2)
      assert live.url == "https://reviewed.ritmica.local/form"
      after_release = state(o)
      assert after_release.page.ready_revision == 2
      assert after_release.page.ready_by == a
      assert after_release.page.version_id == live.version
      assert length(after_release.versions) == length(before.versions) + 1

      assert after_release.actions ==
               before.actions ++ ["publication.ready", "publication.activated"]

      change_address(c)
      assert {:ok, ^live} = SiteReview.publish(r, a, o, 2)
      retry = state(o)
      assert retry.versions == after_release.versions
      assert retry.actions == after_release.actions ++ ["publication.ready"]

      {:ok, next} = Publication.save_draft(a, o, %{"theme" => %{"name" => "Third"}}, 2)

      assert_unchanged(o, {:error, :idempotency_conflict}, fn ->
        SiteReview.publish(%{r | page: next, revision: 3}, a, o, 3)
      end)
    end

    test "address change rolls back readiness and audit and preserves cached public form", c do
      %{actor: a, org: o, review: r} = c
      change_address(c)
      assert {:ok, old} = Publication.form(c.s.org.slug, "page", nil)
      assert_unchanged(o, {:error, :stale_address}, fn -> SiteReview.publish(r, a, o, 2) end)
      assert {:ok, ^old} = Publication.form(c.s.org.slug, "page", nil)
    end

    test "a different primary form invalidates the review", %{actor: a, org: o, review: r} do
      {:ok, other} =
        Publication.create_form(a, o, %{"name" => "Other", "slug" => "other", "type" => "custom"})

      {:ok, _} = Publication.mark_ready(a, o, other.id, other.revision, nil)
      {:ok, _} = Publication.publish(a, o, other.id, other.revision, "other")
      {:ok, _} = Publication.set_primary(a, o, other.id)
      assert_unchanged(o, {:error, :stale_address}, fn -> SiteReview.publish(r, a, o, 2) end)
    end

    test "new release or draft invalidates a different command", %{actor: a, org: o, review: r} do
      {:ok, live} = SiteReview.publish(r, a, o, 2)

      assert_unchanged(o, {:error, {:stale, live.version}}, fn ->
        SiteReview.publish(%{r | key: "other"}, a, o, 2)
      end)

      {:ok, _} = Publication.save_draft(a, o, %{"theme" => %{"name" => "Third"}}, 2)
      assert_unchanged(o, {:error, {:stale, 3}}, fn -> SiteReview.publish(r, a, o, 2) end)
    end

    test "facade rejects a foreign or incomplete snapshot", %{actor: actor, org: org, review: r} do
      review =
        Map.take(r.page, [:revision, :version_id, :primary_form_id, :address])
        |> Map.merge(%{form_id: r.page.id, org: org})

      for invalid <- [%{review | org: org + 1}, Map.delete(review, :address)] do
        assert_unchanged(org, {:error, :publication_not_ready}, fn ->
          Publication.publish_reviewed(actor, org, invalid, r.key)
        end)
      end
    end

    test "review binds company and revision and rechecks rights on retry", %{
      s: s,
      actor: a,
      org: o,
      review: r
    } do
      other = studio("other-review")

      assert_unchanged(o, {:error, :publication_not_ready}, fn ->
        SiteReview.publish(r, a, other.org.id, 2)
      end)

      assert_unchanged(o, {:error, :publication_not_ready}, fn ->
        SiteReview.publish(r, a, o, 3)
      end)

      {:ok, _} = SiteReview.publish(r, a, o, 2)
      second = account("Second owner")
      grant(s.operator, s.org, second, :owner)
      {:ok, _} = Ritmica.Identity.revoke_member(second.id, o, a)
      assert_unchanged(o, {:error, :forbidden}, fn -> SiteReview.publish(r, a, o, 2) end)
    end

    defp change_address(%{s: s, org: o}) do
      op = s.operator.id
      {:ok, address} = SiteAddresses.claim(op, o, :subdomain, "changed-review")
      {:ok, _} = SiteAddresses.verify(op, o, address.id)
      {:ok, _} = SiteAddresses.set_primary(op, o, address.id)
    end

    defp assert_unchanged(org, error, run) do
      before = state(org)
      assert run.() == error
      assert state(org) == before
    end

    defp state(org) do
      page = Repo.get_by!(Publication.Page, organization_id: org, default_path: true)

      versions =
        Repo.all(from(v in Publication.Version, where: v.organization_id == ^org, order_by: v.id))

      actions =
        Repo.all(
          from(e in Ritmica.Audit,
            where:
              e.organization_id == ^org and
                e.action in ["publication.ready", "publication.activated"],
            order_by: e.id,
            select: e.action
          )
        )

      %{page: page, versions: versions, actions: actions}
    end
  end

  test "operator manages only the subdomain, including via an old editor bookmark" do
    s = studio("change-address")
    public!(s)
    org = s.org.id
    conn = work_conn(s.operator, "address-operator@example.test", "operator")
    {:ok, view, _} = live(conn, "/admin/companies/#{org}/site/editor")
    refute has_element?(view, "#publication-editor")
    refute has_element?(view, "a", "Формы и оформление")
    view |> element("#operator-change-domain") |> render_click()

    assert render_submit(form(view, "#operator-domain", %{host: "www"})) =~
             "используется платформой"

    render_submit(form(view, "#operator-domain", %{host: "new-address"}))
    assert render(view) =~ "new-address.ritmica.local"
    owner = staff_conn(s.owner, "address-owner@example.test")
    {:ok, editor, _} = live(owner, "/panel/companies/#{org}/online-booking?tab=address")
    assert has_element?(editor, "h1", "Онлайн-запись")

    for {section, label} <- [{"site", "Сайт"}, {"app", "Приложение"}] do
      path = "/panel/companies/#{org}/network/channels/#{section}"

      assert has_element?(
               editor,
               "#work-sidebar-nav [aria-label='Продвижение'] a[href^='#{path}']",
               label
             )

      assert {:ok, channel, _} = live(owner, path)
      assert has_element?(channel, "h1", label)
      assert has_element?(channel, "main", "В разработке")
    end

    refute has_element?(editor, "#publication-address-request")
  end

  test "published form and preview share the first step for service and performer scenarios" do
    alias Ritmica.Publication

    s = studio("preview-first-step")
    public!(s)
    trainer = performer(s)
    org = s.org.id
    path = Publication.permanent_path(s.org.slug)
    owner = staff_conn(s.owner, "first-step@example.test")

    for {branches, scenarios} <- [
          {1,
           [
             {"service_first", "service", "Выберите услугу", s.service.name},
             {"performer_first", "performer", "Выберите специалиста", trainer.name}
           ]},
          {2,
           [
             {"service_first", "branch", "Выберите локацию", "Вторая студия"},
             {"performer_first", "branch", "Выберите локацию", "Вторая студия"}
           ]}
        ] do
      if branches == 2 do
        second = add_branch(s, "Вторая студия")
        offer(s, trainer, second)
      end

      for {scenario, step, _title, option} <- scenarios do
        {:ok, _} =
          Publication.save_draft(s.owner.id, org, %{"form_type" => nil, "paths" => [scenario]})

        {:ok, draft} = Publication.preview(s.owner.id, org)

        preview_path = "/panel/companies/#{org}/booking-preview/#{draft.id}"
        preview = get(owner, preview_path)
        assert html_response(preview, 200) =~ ~s(data-first-step="#{step}")
        assert preview.resp_body =~ "Предпросмотр"
        assert preview.resp_body =~ option
        assert {:ok, _} = publish_site(s.operator, s.owner, s.org)

        response = build_conn() |> put_req_header("accept", "text/html") |> get(path)
        assert html_response(response, 200) =~ ~s(data-first-step="#{step}")
      end
    end
  end

  test "the live preview is private and the popup opens the selected snapshot" do
    alias Ritmica.Publication
    alias Ritmica.Publication.EditorPreview

    s = studio("private-live-preview")
    other = studio("other-live-preview")
    public!(s)
    public!(other)
    performer(s)

    photo =
      "data:image/png;base64," <>
        Base.encode64(File.read!("priv/static/brand/exports/png/ritmica-symbol-light-128.png"))

    {:ok, _} =
      Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
        gallery: [%{"data" => photo}]
      })

    {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{"paths" => ["service_first"]})
    {:ok, page} = Publication.preview(s.owner.id, s.org.id)
    {:ok, _} = publish_site(s.operator, s.owner, s.org)

    owner = staff_conn(s.owner, "live-preview@example.test")
    outsider = staff_conn(other.owner, "outside-preview@example.test")
    path = "/panel/companies/#{s.org.id}/booking-preview/#{page.id}"
    scope = {s.owner.id, s.org.id, page.id, :staff}
    content = put_in(page.content, ["theme", "name"], "Только в редакторе")
    token = EditorPreview.put(scope, content)

    live = "?live=" <> token
    assert html_response(get(owner, path <> live), 200) =~ "Только в редакторе"
    assert html_response(get(outsider, path <> live), 404)
    assert html_response(get(build_conn(), path <> live), 404)
    catalog = get(owner, path <> "/catalog" <> live)
    refute response(catalog, 200) =~ "data:image"
    [offer] = json_response(catalog, 200)["data"]["offerings"]
    [image] = offer["service"]["gallery"]
    assert image["large"] =~ "/gallery-photo?"
    assert <<"RIFF", _::32, "WEBP", _::binary>> = response(get(owner, image["large"]), 200)
    assert response(get(build_conn(), image["large"]), 404)
    assert response(get(outsider, image["large"]), 404)

    popup = html_response(get(owner, path <> live <> "&container=popup&panel=left"), 200)
    assert popup =~ ~s(data-ritmica-panel="left")
    assert popup =~ "/work-assets/booking-embed.js"
    assert popup =~ "embed=modal"
    assert popup =~ token

    refute html_response(get(owner, path), 200) =~ "Только в редакторе"

    published =
      build_conn()
      |> put_req_header("accept", "text/html")
      |> get(Publication.permanent_path(s.org.slug))

    refute html_response(published, 200) =~ "Только в редакторе"

    EditorPreview.put(scope, page.content)
    assert html_response(get(owner, path <> live), 404)
    assert response(get(owner, image["large"]), 404)
  end

  test "Classic and Custom preview use the published page, settings and first choice" do
    alias Ritmica.Publication
    alias Ritmica.Publication.IndividualScenario

    s = studio("modern-booking-preview")
    public!(s)
    trainer = performer(s)
    shift(s, trainer)
    owner = staff_conn(s.owner, "modern-preview@example.test")
    org = s.org.id

    {:ok, address} = Ritmica.SiteAddresses.claim(s.operator.id, org, :subdomain, s.org.slug)
    {:ok, _} = Ritmica.SiteAddresses.verify(s.operator.id, org, address.id)
    {:ok, _} = Ritmica.SiteAddresses.set_primary(s.operator.id, org, address.id)

    for {type, first} <- [{"classic", "classic"}, {"custom", "performer"}] do
      {:ok, draft} =
        Publication.create_form(s.owner.id, org, %{"name" => type, "slug" => type, "type" => type})

      theme = %{
        "services" => "Занятия",
        "performers" => "Тренеры",
        "name" => "Студия #{type}",
        "palette" => "dark",
        "color" => "#325070"
      }

      config = %{"theme" => theme}

      scenario = %{
        IndividualScenario.defaults()
        | "format" => "steps",
          "order" => ~w(performer service time)
      }

      config = if type == "custom", do: Map.put(config, "individual", scenario), else: config

      {:ok, draft} = Publication.save_draft(s.owner.id, org, draft.id, config, draft.revision)
      preview_url = "/panel/companies/#{org}/booking-preview/#{draft.id}"
      preview = html_response(get(owner, preview_url), 200)

      {:ok, _} = Publication.mark_ready(s.owner.id, org, draft.id, draft.revision, nil)
      {:ok, _} = Publication.publish(s.operator.id, org, draft.id, draft.revision, type, nil)

      released =
        build_conn()
        |> put_req_header("accept", "text/html")
        |> get("/public/#{s.org.slug}/f/#{type}")
        |> html_response(200)

      for html <- [preview, released] do
        assert html =~ "booking-page-#{type}"
        assert html =~ ~s(data-first-step="#{first}")
        assert html =~ "booking-dark"
        assert html =~ "--booking-accent:#325070"
      end

      assert browser_config(preview)["content"]["terminology"] == %{
               "services" => "Занятия",
               "performers" => "Тренеры"
             }

      assert %{"data" => %{"version" => revision}} =
               json_response(
                 get(owner, preview_url <> "/catalog?view=catalog&revision=#{draft.revision}"),
                 200
               )

      assert revision == draft.revision
      config_keys = ~w(content form_type available_login_methods business_mode)

      assert Map.take(browser_config(preview), config_keys) ==
               Map.take(browser_config(released), config_keys)
    end
  end

  test "online booking publishes only the owner-reviewed revision and enforces iframe origins" do
    alias Ritmica.{Organizations, Publication, SiteAddresses}

    s = studio("stage-six-publication")
    org = s.org.id
    actor = s.operator.id
    {:ok, _} = Organizations.set_blocks(actor, org, [:online_booking, :group_classes])
    trainer = performer(s)
    shift(s, trainer)

    owner = staff_conn(s.owner, "site-owner@example.test")
    {:ok, _} = Publication.save_draft(s.owner.id, org, %{"theme" => %{"name" => "Студия A"}})
    {:ok, address} = SiteAddresses.change_subdomain(actor, org, s.org.slug)
    {:ok, _} = SiteAddresses.verify(actor, org, address.id)
    {:ok, _} = SiteAddresses.set_primary(actor, org, address.id)
    {:ok, _} = Publication.mark_ready(s.owner.id, org, 1)
    {:ok, _} = Publication.save_draft(s.owner.id, org, %{"theme" => %{"name" => "Студия B"}}, 1)
    assert {:error, {:stale, 2}} = Publication.publish(s.owner.id, org, 1, "stale")
    assert {:error, :not_found} = Publication.current(org)

    {:ok, %{revision: 3}} =
      Publication.save_draft(s.owner.id, org, %{"origins" => ["https://studio.example"]}, 2)

    assert {:ok, _} = Publication.mark_ready(s.owner.id, org, 3)
    {:ok, draft} = Publication.preview(s.owner.id, org)
    review = "/panel/companies/#{org}/booking-preview/#{draft.id}?booking=1&revision=3"
    assert html_response(get(owner, review), 200) =~ ~s(data-first-step="classic")
    assert html_response(get(owner, review), 200) =~ "booking-page-classic"

    assert {:ok, _} = Publication.publish(s.owner.id, org, 3, "legacy")

    path = Publication.permanent_path(s.org.slug)
    page = build_conn() |> put_req_header("accept", "text/html") |> get(path)
    assert html_response(page, 200) =~ "Студия B"
    assert html_response(page, 200) =~ ~s(data-first-step="classic")
    assert html_response(page, 200) =~ "booking-page-classic"

    assert get_resp_header(page, "content-security-policy") == [
             "frame-ancestors 'self' https://studio.example"
           ]

    version = json_response(get(build_conn(), path), 200)["data"]["version"]
    assert is_integer(version)

    allowed =
      build_conn()
      |> put_req_header("accept", "text/html")
      |> put_req_header("sec-fetch-dest", "iframe")
      |> put_req_header("referer", "https://studio.example/booking")
      |> get(path <> "?embed=inline")

    assert html_response(allowed, 200) =~ "Студия B"

    forbidden =
      build_conn()
      |> put_req_header("accept", "text/html")
      |> put_req_header("sec-fetch-dest", "iframe")
      |> put_req_header("referer", "https://another.example/")
      |> get(path <> "?embed=inline")

    assert html_response(forbidden, 403) =~ "не разрешён"

    %{"data" => %{"options" => [%{"offer_token" => quote}]}} =
      get(build_conn(), path <> "/availability", %{
        "view" => "time",
        "branch_id" => s.branch.id,
        "service_id" => s.service.id,
        "performer_id" => trainer.id,
        "date" => to_string(s.day),
        "week_start" => to_string(s.day),
        "starts_at" => DateTime.to_iso8601(moment(s, ~T[10:00:00]))
      })
      |> json_response(200)

    booking =
      build_conn()
      |> put_req_header("idempotency-key", "stage-six-public")
      |> post(path <> "/bookings", %{
        "name" => "Публичный клиент",
        "phone" => "+79992345678",
        "requests" => [
          %{
            "branch_id" => s.branch.id,
            "service_id" => s.service.id,
            "performer_id" => trainer.id,
            "starts_at" => DateTime.to_iso8601(moment(s, ~T[10:00:00])),
            "offer_token" => quote
          }
        ]
      })

    assert %{"data" => [visit]} = json_response(booking, 200)
    assert Repo.get!(Ritmica.Scheduling.Booking, visit).branch_id == s.branch.id

    staff = account("Инструктор")
    grant(s.owner, s.org, staff, :performer, [s.branch])
    {:ok, _} = Ritmica.Catalog.link_performer_account(s.owner.id, org, trainer.id, staff.id)
    staff = staff_conn(staff, "site-trainer@example.test")
    journal = "/panel/companies/#{org}/locations/#{s.branch.id}/journal?day=#{s.day}&view=list"
    assert {:ok, _, journal_html} = live(staff, journal)
    assert journal_html =~ "Расписание"
    assert journal_html =~ "Публичный клиент"

    assert {:ok, _} = Publication.unpublish(s.owner.id, org)
    assert html_response(build_conn() |> put_req_header("accept", "text/html") |> get(path), 404)

    assert {:ok, %{"theme" => %{"name" => "Студия B"}}} =
             Publication.preview_version(s.owner.id, org, version)

    assert {:ok, _} = Publication.rollback(s.owner.id, org, version)

    assert html_response(build_conn() |> put_req_header("accept", "text/html") |> get(path), 200) =~
             "Студия B"
  end

  test "a second owner tab detects a stale form and a branch admin sees only allowed links" do
    alias Ritmica.{Publication, SiteAddresses}

    s = studio("forms-workplace")
    public!(s)
    org = s.org.id
    operator = s.operator.id
    second_branch = add_branch(s, "Сокол")
    performer(s)
    performer(s, "Сотрудник Сокола", second_branch)
    editor = "/panel/companies/#{org}/online-booking"
    owner = staff_conn(s.owner, "forms-owner@example.test")
    {:ok, view, html} = live(owner, editor)
    assert html =~ "Выберите локацию"
    refute has_element?(view, "#publication-settings")
    {:ok, page} = Publication.save_draft(s.owner.id, org, %{})
    {:ok, address} = SiteAddresses.claim(operator, org, :subdomain, s.org.slug)
    {:ok, _} = SiteAddresses.verify(operator, org, address.id)
    {:ok, _} = SiteAddresses.set_primary(operator, org, address.id)

    {:ok, _} = Publication.mark_ready(s.owner.id, org, 1)
    {:ok, _} = Publication.publish(s.owner.id, org, 1, "shared")
    {:ok, _, before} = Publication.current(org)
    {:ok, shared, _} = live(owner, editor <> "/release?form=#{page.id}")
    refute has_element?(shared, "#publication-settings")
    selected = "/panel/companies/#{org}/settings/online-booking?branch=#{s.branch.id}"
    {:ok, summary, _} = live(owner, editor <> "?branch=#{s.branch.id}")
    assert has_element?(summary, "#configure-booking[href='#{selected}']")

    refute has_element?(
             summary,
             "#publication-settings, #location-visible, #location-preview-trigger, header #branch-settings-tabs, #booking-related"
           )

    render_submit(summary, "save", %{"settings" => %{"visible" => "false"}})

    assert {:ok, %{new: true, visible: true}} =
             Publication.location_page(s.owner.id, org, s.branch.id)

    {:ok, first, _} = live(owner, selected)
    {:ok, second, _} = live(owner, selected)

    assert render_change(first, "change", %{"settings" => %{"services" => "Курсы"}}) =~
             "data-unsaved"

    assert render_submit(first, "save", %{"settings" => %{"services" => "Курсы"}}) =~
             "Настройки сохранены"

    assert render_submit(second, "save", %{"settings" => %{"services" => "Занятия"}}) =~
             "Страница изменилась"

    assert {:ok, _, ^before} = Publication.current(org)
    assert {:ok, [_, local]} = Publication.list_forms(s.owner.id, org)
    assert local.content["branch_ids"] == [s.branch.id]
    assert local.content["theme"]["services"] == "Курсы"
    assert {:ok, %{new: true}} = Publication.location_page(s.owner.id, org, second_branch.id)
    assert {:ok, reopened, _} = live(owner, editor <> "/release?form=#{local.id}")
    assert has_element?(reopened, "#publication-settings", "Курсы")

    assert has_element?(first, "header #branch-settings-tabs a[aria-current=page]", "Страница")
    refute has_element?(first, "header #branch-settings-tabs a", "Статус и ссылка")
    assert has_element?(first, "main #booking-status-and-link", "Статус и ссылка")

    for link <- ["Правила записи и отмены", "Языки"] do
      {:ok, current, _} = live(owner, selected)

      {:ok, related, _} =
        current
        |> element("header #branch-settings-tabs a", link)
        |> render_click()
        |> follow_redirect(owner)

      assert has_element?(
               related,
               "header #branch-settings-tabs a[href='#{selected}']",
               "Страница"
             )

      assert has_element?(related, "header #branch-settings-tabs a[aria-current=page]", link)
      refute has_element?(related, "main #branch-settings-tabs")
      assert has_element?(related, "#workplace-sidebar[data-workspace-branch='#{s.branch.id}']")
    end

    for link <- ["Услуги", "Сотрудники", "Профиль компании", "Настройки локации"] do
      {:ok, current, _} = live(owner, selected)
      refute has_element?(current, "header #branch-settings-tabs a", link)

      {:ok, related, _} =
        current
        |> element("#booking-related a", link)
        |> render_click()
        |> follow_redirect(owner)

      refute has_element?(related, "header #branch-settings-tabs a", "Страница")
      assert has_element?(related, "header .work-back-link[href='#{selected}']")
      assert has_element?(related, "#workplace-sidebar[data-workspace-branch='#{s.branch.id}']")
    end

    {:ok, reopened, _} = live(owner, selected)
    refute has_element?(reopened, "#site-review")

    render_submit(reopened, "save", %{
      "settings" => %{"branch_id" => to_string(second_branch.id), "services" => "Занятия"}
    })

    refute has_element?(reopened, "#publication-settings")

    assert {:ok, %{values: %{"services" => "Курсы"}}} =
             Publication.location_page(s.owner.id, org, s.branch.id)

    assert {:ok, %{new: true}} = Publication.location_page(s.owner.id, org, second_branch.id)

    {:ok, custom} =
      Publication.create_form(s.owner.id, org, %{
        "name" => "Запись на Соколе",
        "slug" => "sokol",
        "type" => "custom",
        "branch_ids" => [second_branch.id]
      })

    {:ok, _} = Publication.mark_ready(s.owner.id, org, custom.id, 1, nil)
    {:ok, _} = Publication.publish(operator, org, custom.id, 1, "sokol")

    assert {:ok, %{primary: true}} = Publication.preview(s.owner.id, org, page.id)
    invalid_branch = max(s.branch.id, second_branch.id) + 1

    {:ok, denied_release, _} =
      live(owner, editor <> "/release?branch=#{invalid_branch}&form=#{custom.id}")

    refute has_element?(denied_release, "#site-review, #site-publish")
    render_click(denied_release, "primary-form", %{"id" => to_string(custom.id)})
    assert {:ok, %{primary: true}} = Publication.preview(s.owner.id, org, page.id)
    assert {:ok, %{primary: false}} = Publication.preview(s.owner.id, org, custom.id)

    admin = account("Администратор")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    admin_conn = staff_conn(admin, "forms-admin@example.test")
    journal = "/panel/companies/#{org}/locations/#{s.branch.id}/journal"
    editor_location = editor <> "?branch=#{s.branch.id}"
    {:ok, admin_journal, _} = live(admin_conn, journal)
    expected_menu = sidebar_destinations(admin_journal)

    {:ok, admin_view, admin_html} = live(admin_conn, editor_location)
    assert sidebar_destinations(admin_view) == expected_menu
    assert has_element?(admin_view, "#workplace-sidebar[data-workspace-branch='#{s.branch.id}']")
    assert has_element?(admin_view, "#sidebar-journal-calendar[data-journal^='#{journal}']")

    assert has_element?(
             admin_view,
             "#work-sidebar-nav a[href='#{editor_location}'][aria-current=page]"
           )

    refute has_element?(
             admin_view,
             "#work-branch-menu a[data-workspace-option='#{second_branch.id}']"
           )

    {:ok, %{url: url}} = Publication.location_page(s.owner.id, org, s.branch.id)
    assert is_binary(url)
    assert has_element?(admin_view, "#publication-link[value='#{url}']")
    assert has_element?(admin_view, "a[href='#{url}']", "Открыть")
    assert has_element?(admin_view, "[data-copy-field=publication-link]", "Скопировать")

    refute has_element?(
             admin_view,
             "#location-visible, header #branch-settings-tabs, #booking-related, #location-preview-trigger"
           )

    refute has_element?(admin_view, "#configure-booking")
    {:ok, blocked_settings, _} = live(admin_conn, selected)
    refute has_element?(blocked_settings, "#publication-settings, header #branch-settings-tabs")
    refute admin_html =~ "Курсы"
    refute admin_html =~ "Запись на Соколе"
    refute has_element?(admin_view, "#publication-settings")

    assert {:error, :forbidden} =
             Publication.save_location_page(admin.id, org, s.branch.id, nil, %{})

    assert {:error, :forbidden} = Publication.publish(admin.id, org, page.id, 2, "forged")

    render_patch(admin_view, editor <> "?form=#{custom.id}")
    refute has_element?(admin_view, "#publication-links")
    refute render(admin_view) =~ "Запись на Соколе"

    for target <- [
          editor_location <> "&form=#{custom.id}",
          editor <> "?branch=#{second_branch.id}&form=#{custom.id}",
          editor <> "/release?form=#{page.id}",
          editor <> "/release?branch=#{second_branch.id}&form=#{custom.id}"
        ] do
      {:ok, denied, _} = live(admin_conn, target)

      refute has_element?(
               denied,
               "#workplace-sidebar[data-workspace-branch='#{second_branch.id}']"
             )

      refute has_element?(
               denied,
               "#work-branch-menu a[data-workspace-option='#{second_branch.id}']"
             )

      refute has_element?(denied, "#site-review, #site-publish, #publication-settings")
      refute has_element?(denied, "main a[href*='/f/sokol'], main input[value*='/f/sokol']")
    end
  end

  test "Master uses the journal workspace and a revoked session cannot create a location page" do
    s = studio("location-master", :master)
    public!(s)
    owner = staff_conn(s.owner, "single-owner@example.test")
    base = "/panel/companies/#{s.org.id}"
    {:ok, journal, _} = live(owner, base <> "/locations/#{s.branch.id}/journal")
    {:ok, editor, _} = live(owner, base <> "/settings/online-booking")
    assert sidebar_destinations(editor) == sidebar_destinations(journal)
    assert has_element?(editor, "#publication-settings")
    refute has_element?(editor, "[name='settings[performers]']")
    refute has_element?(editor, "#booking-related a", "Сотрудники")
    assert has_element?(editor, "#booking-related a", "Настройки локации")
    refute has_element?(editor, "iframe")
    editor |> element("#location-preview-trigger") |> render_click()
    assert has_element?(editor, "dialog#publication-live-preview iframe")
    editor |> element("#publication-live-preview [data-group-close]") |> render_click()
    refute has_element?(editor, "iframe")
    {:ok, page} = Ritmica.Publication.location_page(s.owner.id, s.org.id, s.branch.id)
    other = account("Second owner")
    grant(s.operator, s.org, other, :owner)
    {:ok, _} = Ritmica.Identity.revoke_member(other.id, s.org.id, s.owner.id)

    assert {:error, :forbidden} =
             Ritmica.Publication.save_location_page(
               s.owner.id,
               s.org.id,
               s.branch.id,
               page.stamp,
               page.values
             )

    assert_redirect(editor, "/panel/sign-in")
    assert_redirect(journal, "/panel/sign-in")
    assert {:ok, []} = Ritmica.Publication.list_forms(other.id, s.org.id)
  end

  for mode <- [:master, :pro] do
    test "the #{mode} owner can hide and restore public address details" do
      alias Ritmica.{Organizations, Publication, SiteAddresses}
      mode = unquote(mode)
      slug = "address-switch-#{mode}"
      s = studio(slug, mode)
      public!(s)
      performer(s)
      actor = s.owner.id
      org = s.org.id
      branch = s.branch.id
      address = "Вход со двора, дом 4"
      directions = "Второй этаж"
      yandex = "https://yandex.ru/maps/?text=Studio"

      point = %{
        "address" => address,
        "lat" => 55.1,
        "lon" => 37.2,
        "source" => "dadata",
        "confirmed" => true
      }

      assert {:ok, _} =
               Organizations.update_branch(actor, org, branch, %{
                 address: address,
                 directions: directions,
                 yandex_url: yandex,
                 map_point: point
               })

      {:ok, binding} = SiteAddresses.claim(s.operator.id, org, :subdomain, slug)
      {:ok, _} = SiteAddresses.verify(s.operator.id, org, binding.id)
      {:ok, _} = SiteAddresses.set_primary(s.operator.id, org, binding.id)
      {:ok, initial} = Publication.location_page(actor, org, branch)

      {:ok, page} =
        Publication.save_location_page(actor, org, branch, initial.stamp, initial.values)

      {host, path} = {URI.parse(page.url).host, URI.parse(page.url).path}

      get_card = fn ->
        build_conn()
        |> Map.put(:host, host)
        |> get(path <> "/catalog?view=catalog")
        |> json_response(200)
        |> Map.fetch!("data")
      end

      assert %{
               "branch" => %{
                 "address" => ^address,
                 "directions" => ^directions,
                 "map_point" => %{"lat" => 55.1}
               },
               "card" => %{"links" => %{"yandex" => ^yandex}}
             } = get_card.()

      conn = staff_conn(s.owner, "#{slug}-owner@example.test")

      {:ok, editor, _} =
        live(conn, "/panel/companies/#{org}/settings/online-booking?branch=#{branch}")

      assert has_element?(editor, "#location-address-visible[aria-checked=true]")

      assert render_submit(editor, "save", %{"settings" => %{"address_visible" => "false"}}) =~
               "Настройки сохранены."

      assert has_element?(editor, "#location-address-visible[aria-checked=false]")
      hidden = get_card.()

      assert Map.take(
               hidden["branch"],
               ~w(address directions landmarks map_point map_preview_url)
             ) ==
               Map.new(~w(address directions landmarks map_point map_preview_url), &{&1, nil})

      refute Map.has_key?(hidden["card"]["links"], "yandex")

      assert {:ok, %{address: ^address, map_point: ^point, directions: ^directions}} =
               Organizations.get_branch(actor, org, branch)

      assert render_submit(editor, "save", %{"settings" => %{"address_visible" => "true"}}) =~
               "Настройки сохранены."

      assert has_element?(editor, "#location-address-visible[aria-checked=true]")
      restored = get_card.()
      assert restored["branch"]["address"] == address
      assert restored["card"]["links"]["yandex"] == yandex

      if s.org.mode == :master do
        assert {:ok, _} = Organizations.update_branch(actor, org, branch, %{address: ""})
        without_address = get_card.()
        assert without_address["branch"]["directions"] == nil
        assert without_address["branch"]["map_point"] == nil
        refute Map.has_key?(without_address["card"]["links"], "yandex")
      end
    end
  end

  test "a first cover is private until atomic save, and a failed replacement preserves the release" do
    alias Ritmica.Publication
    s = studio("first-cover")
    public!(s)
    performer(s)
    org = s.org.id
    actor = s.owner.id
    branch = s.branch.id
    {:ok, _} = Publication.save_draft(actor, org, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)
    {:ok, page} = Publication.location_page(actor, org, branch)
    assert page.values["button_color"] == "#48010C"
    assert page.values["icon_color"] == "#48010C"
    assert page.values["gradient_color"] == ""
    original = File.read!("priv/static/brand/exports/png/ritmica-symbol-light-128.png")
    assert {:ok, asset} = Publication.prepare_cover(original, nil)

    values =
      Map.merge(page.values, %{
        "cover" => asset.id,
        "button_color" => "#232323",
        "gradient_color" => "#515151"
      })

    {:ok, content} = Publication.configure_location(page.draft, values)

    token =
      Publication.put_preview(
        {actor, org, :location},
        {branch, nil, page.revision, content, asset}
      )

    assert {:ok, {^original, _}} =
             Publication.location_asset(actor, org, token, asset.id, "original")

    assert {:error, :not_found} =
             Publication.location_asset(s.operator.id, org, token, asset.id, "original")

    assert {:ok, %{new: true}} = Publication.location_page(actor, org, branch)

    assert {:ok, saved} =
             Publication.save_location_page(actor, org, branch, page.stamp, values, asset)

    assert {:error, :not_found} =
             Publication.location_asset(actor, org, token, asset.id, "original")

    assert {:ok, {^original, _}} = Publication.cover_original(actor, org, saved.form, asset.id)
    assert {:error, _} = Publication.prepare_cover("invalid", nil)

    assert {:error, {:invalid_branding, _}} =
             Publication.save_location_page(
               actor,
               org,
               branch,
               saved.stamp,
               Map.put(values, "gradient_color", "#ffffff")
             )

    assert {:ok, ^saved} = Publication.location_page(actor, org, branch)
    assert {:ok, _} = Publication.public_variant(s.org.slug, saved.form, asset.id, "480")

    {:ok, hidden} =
      Publication.save_location_page(actor, org, branch, saved.stamp, %{"visible" => "false"})

    assert {:error, :not_found} =
             Publication.public_variant(s.org.slug, saved.form, asset.id, "480")

    assert {:ok, {^original, _}} = Publication.cover_original(actor, org, hidden.form, asset.id)

    assert {:ok, ^saved} =
             Publication.save_location_page(actor, org, branch, hidden.stamp, %{
               "visible" => "true"
             })

    assert {:ok, _} = Publication.public_variant(s.org.slug, saved.form, asset.id, "480")

    assert {:ok, removed} =
             Publication.save_location_page(
               actor,
               org,
               branch,
               saved.stamp,
               Map.put(values, "cover", nil)
             )

    refute removed.values["cover"]
    assert removed.values["gradient_color"] == "#515151"
    assert {:ok, {^original, _}} = Publication.cover_original(actor, org, saved.form, asset.id)
  end

  test "the demo binding edits only its own release alongside an older local page" do
    alias Ritmica.Publication
    s = studio("demo-binding")
    public!(s)
    performer(s)
    org = s.org.id
    actor = s.owner.id
    branch = s.branch.id
    {:ok, _} = Publication.save_draft(actor, org, %{})
    {:ok, primary} = publish_site(s.operator, s.owner, s.org)
    {:ok, initial} = Publication.location_page(actor, org, branch)

    {:ok, original} =
      Publication.save_location_page(actor, org, branch, initial.stamp, initial.values)

    {:ok, legacy} =
      Publication.create_form(actor, org, %{
        "type" => "classic",
        "name" => "Training",
        "slug" => "training",
        "branch_ids" => [branch]
      })

    {:ok, _} = Publication.mark_ready(actor, org, legacy.id, 1, nil)
    {:ok, old} = Publication.publish(actor, org, legacy.id, 1, "training", nil)
    assert {:ok, %{status: :review}} = Publication.location_page(actor, org, branch)
    previous = Application.fetch_env(:ritmica, :demo_location_forms)

    on_exit(fn ->
      case previous do
        :error -> Application.delete_env(:ritmica, :demo_location_forms)
        {:ok, value} -> Application.put_env(:ritmica, :demo_location_forms, value)
      end
    end)

    Application.put_env(:ritmica, :demo_location_forms, %{{org, branch} => original.form})
    assert {:ok, page} = Publication.location_page(actor, org, branch)
    assert page.form == original.form

    assert {:ok, saved} =
             Publication.save_location_page(actor, org, branch, page.stamp, %{
               "services" => "Курсы"
             })

    assert saved.values["services"] == "Курсы"
    assert saved.form == original.form
    host = URI.parse(primary.url).host

    read = fn path ->
      get(%{build_conn() | host: host, scheme: :https, port: 443}, path)
      |> json_response(200)
      |> Map.fetch!("data")
    end

    assert read.("/f/training")["version"] == old.version
    assert read.("/form")["version"] == primary.version

    assert read.("/" <> Ritmica.SiteAddresses.branch_path(org, branch))["form_id"] ==
             original.form

    Application.put_env(:ritmica, :demo_location_forms, %{{org, branch} => -1})
    assert {:ok, %{status: :review}} = Publication.location_page(actor, org, branch)
  end

  test "withdrawn pages, divergent drafts and ambiguous mappings never overwrite history" do
    alias Ritmica.Publication
    s = studio("location-history")
    public!(s)
    performer(s)
    org = s.org.id
    actor = s.owner.id
    branch = s.branch.id
    other = add_branch(s)
    {:ok, _} = Publication.save_draft(actor, org, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)
    {:ok, page} = Publication.location_page(actor, org, branch)
    {:ok, local} = Publication.save_location_page(actor, org, branch, page.stamp, page.values)
    {_, _, form, revision, version, _} = local.stamp

    assert {:error, :stale} =
             Publication.save_location_page(actor, org, other.id, local.stamp, page.values)

    assert {:ok, _} = Publication.unpublish(actor, org, form)
    assert {:ok, ^branch} = Publication.location_for_form(actor, org, form)
    assert {:ok, %{status: :review}} = Publication.location_page(actor, org, branch)

    assert {:ok, _} =
             Publication.save_draft(actor, org, form, %{"branch_ids" => [other.id]}, revision)

    assert {:error, :choose_location} = Publication.location_for_form(actor, org, form)

    for id <- [branch, other.id] do
      assert {:ok, %{status: :review}} = Publication.location_page(actor, org, id)
    end

    assert {:ok, %{"branch_ids" => [^branch]}} =
             Publication.preview_version(actor, org, version, form)
  end

  test "a location needs a public offer but no shifts for the first release" do
    alias Ritmica.Publication
    s = studio("page-empty")
    public!(s)

    {:ok, page} =
      Publication.create_form(s.owner.id, s.org.id, %{
        "type" => "classic",
        "branch_ids" => [s.branch.id],
        "name" => "Page",
        "slug" => "page"
      })

    assert {:error, :booking_catalog_empty} =
             Publication.mark_ready(s.owner.id, s.org.id, page.id, page.revision, nil)

    performer(s)
    assert {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, page.id, page.revision, nil)
  end

  test "page labels and contrast are validated across the gradient" do
    alias Ritmica.Publication.Branding
    assert Branding.ink(%{"button_color" => "#eeeeee"}) == "#000000"
    assert Branding.ink(%{"button_color" => "#111111"}) == "#ffffff"

    for {first, last} <- [{"#ffffff", "#000000"}, {"#ff0000", "#008800"}] do
      assert {:error, {:invalid_branding, %{"gradient_color" => _}}} =
               Branding.validate(%{"button_color" => first, "gradient_color" => last}, %{})
    end

    assert {:error, {:invalid_branding, _}} = Branding.validate(%{"performers" => "Other"}, %{})
  end

  defp browser_config(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("#public-booking")
    |> LazyHTML.attribute("data-config")
    |> List.first()
    |> Jason.decode!()
  end

  defp sidebar_destinations(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#work-sidebar-nav a")
    |> Enum.map(fn link ->
      [href] = LazyHTML.attribute(link, "href")
      {href, String.trim(LazyHTML.text(link))}
    end)
  end
end

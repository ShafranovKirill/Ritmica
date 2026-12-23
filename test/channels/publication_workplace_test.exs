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
    assert render(editor) =~ "new-address.ritmica.local"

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
    assert json_response(get(owner, path <> "/catalog" <> live), 200)["data"]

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
    editor = "/panel/companies/#{org}/online-booking"
    site = editor <> "/release"

    {:ok, owner_view, _} = live(owner, editor)

    assert render_submit(owner_view, "save", %{"settings" => publication_settings("Студия A")}) =~
             "Черновик сохранён"

    assert {:ok, %{revision: 1}} = Publication.preview(s.owner.id, org)
    owner_view |> render_patch(editor <> "?tab=preview")
    assert render_submit(owner_view, "ready", %{"revision" => "1"}) =~ "Готово к выпуску"

    {:ok, release_view, _} = live(owner, site)
    {:ok, address} = SiteAddresses.change_subdomain(actor, org, s.org.slug)
    {:ok, _} = SiteAddresses.verify(actor, org, address.id)
    {:ok, _} = SiteAddresses.set_primary(actor, org, address.id)
    assert render_click(release_view, "review", %{}) =~ "Студия A"

    render_patch(owner_view, editor)

    assert render_submit(owner_view, "save", %{"settings" => publication_settings("Студия B")}) =~
             "Черновик сохранён"

    assert render_submit(release_view, "publish", %{"revision" => "1"}) =~ "Данные изменились"
    assert {:error, :not_found} = Publication.current(org)

    {:ok, %{revision: 3}} =
      Publication.save_draft(s.owner.id, org, %{"origins" => ["https://studio.example"]}, 2)

    assert {:ok, _} = Publication.mark_ready(s.owner.id, org, 3)
    assert render_click(release_view, "review", %{}) =~ "Студия B"
    {:ok, draft} = Publication.preview(s.owner.id, org)
    review = "/panel/companies/#{org}/booking-preview/#{draft.id}?booking=1&revision=3"
    assert has_element?(release_view, ~s(#site-reviewed iframe[src="#{review}"]))
    assert html_response(get(owner, review), 200) =~ ~s(data-first-step="classic")
    assert html_response(get(owner, review), 200) =~ "booking-page-classic"

    assert render_submit(release_view, "publish", %{"revision" => "3"}) =~
             "Версия 1 опубликована"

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

    assert render_click(release_view, "unpublish", %{}) =~ "Форма снята с публикации"
    assert html_response(build_conn() |> put_req_header("accept", "text/html") |> get(path), 404)

    assert render_click(release_view, "version-preview", %{"id" => "#{version}"}) =~ "Студия B"

    assert render_click(release_view, "rollback", %{"id" => "#{version}"}) =~
             "Версия восстановлена"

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
    assert html =~ "Какую форму записи создать?"

    render_submit(view, "create-form", %{
      "form" => %{
        "type" => "classic",
        "name" => "Запись на Арбате",
        "slug" => "arbat",
        "branch_ids" => ["#{s.branch.id}"]
      }
    })

    assert {:ok, [page]} = Publication.list_forms(s.owner.id, org)
    selected = editor <> "?form=#{page.id}"

    assert_patch(
      view,
      editor <> "?" <> URI.encode_query(%{form: page.id, branch: s.branch.id, tab: "scenario"})
    )

    {:ok, second_tab, _} = live(owner, selected)

    assert render_submit(view, "save", %{"settings" => publication_settings("Арбат")}) =~
             "Черновик сохранён"

    assert render_submit(second_tab, "save", %{
             "settings" => publication_settings("Старые данные")
           }) =~
             "Черновик изменился"

    assert has_element?(second_tab, "button[phx-click=reload]")
    render_click(second_tab, "reload")
    assert has_element?(second_tab, "input[name='settings[name]'][value='Арбат']")

    {:ok, address} = SiteAddresses.claim(operator, org, :subdomain, s.org.slug)
    {:ok, _} = SiteAddresses.verify(operator, org, address.id)
    {:ok, _} = SiteAddresses.set_primary(operator, org, address.id)

    render_patch(view, selected <> "&tab=preview")
    assert render_submit(view, "ready", %{"revision" => "2"}) =~ "Готово к выпуску"

    release_path =
      editor <> "/release?" <> URI.encode_query(%{form: page.id, branch: s.branch.id})

    {:ok, release, _} =
      view
      |> element("a[href='#{release_path}']")
      |> render_click()
      |> follow_redirect(owner, release_path)

    assert render_click(release, "review") =~ "Арбат"
    assert render_submit(release, "publish", %{"revision" => "2"}) =~ "Версия 1 опубликована"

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

    assert admin_html =~ "Запись на Арбате"
    refute admin_html =~ "Запись на Соколе"
    refute has_element?(admin_view, "#publication-settings")
    assert has_element?(admin_view, "#publication-link[value$='?branch_id=#{s.branch.id}']")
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

  defp publication_settings(name) do
    %{
      "scenario" => "service_first",
      "groups" => "true",
      "specific" => "false",
      "mode" => "guest",
      "name" => name,
      "description" => "",
      "contacts" => "",
      "color" => "#593f70",
      "service" => "",
      "performer" => "",
      "vk" => "true",
      "call" => "true",
      "sms" => "true",
      "telegram" => "false",
      "email_login" => "false",
      "branding" => "true",
      "fields" => %{
        "name" => %{"visible" => "true", "required" => "true"},
        "phone" => %{"visible" => "true", "required" => "true"}
      }
    }
  end
end

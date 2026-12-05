defmodule Ritmica.PublicationWorkplaceTest do
  use Ritmica.DataCase, async: false
  import Plug.Conn, only: [put_req_header: 3, get_resp_header: 2]
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2, work_conn: 3]

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "an owner requests a platform address before creating a form" do
    alias Ritmica.SiteAddresses

    s = studio("request-address")
    public!(s)
    org = s.org.id
    editor = "/admin/organizations/#{org}/online-booking?tab=address"
    owner = staff_conn(s.owner, "address-owner@example.test")
    {:ok, view, _} = live(owner, editor)

    assert render_change(view, "check-address", %{"host" => " WWW "}) =~ "используется платформой"

    assert render_change(view, "check-address", %{"host" => "New-Address"}) =~
             "Доступен адрес https://new-address.ritmica.local"

    assert render_submit(view, "request-address", %{"host" => " New-Address "}) =~
             "Заявка на https://new-address.ritmica.local передана оператору"

    assert {:ok, []} = SiteAddresses.list(s.operator.id, org)

    operator = work_conn(s.operator, "address-operator@example.test", "operator")
    {:ok, _, html} = live(operator, "/operator/organizations/#{org}/site")
    assert html =~ "Владелец запросил https://new-address.ritmica.local"

    admin = account("Reception")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    assert {:error, :forbidden} = SiteAddresses.request_subdomain(admin.id, org, "replacement")
    assert {:error, :forbidden} = SiteAddresses.claim(s.owner.id, org, :subdomain, "replacement")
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
             {"service_first", "branch", "Выберите филиал", "Вторая студия"},
             {"performer_first", "branch", "Выберите филиал", "Вторая студия"}
           ]}
        ] do
      if branches == 2 do
        second = add_branch(s, "Вторая студия")
        offer(s, trainer, second)
      end

      for {scenario, step, _title, option} <- scenarios do
        {:ok, _} = Publication.save_draft(s.owner.id, org, %{"paths" => [scenario]})
        {:ok, draft} = Publication.preview(s.owner.id, org)

        preview_path = "/admin/organizations/#{org}/booking-preview/#{draft.id}"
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
    path = "/admin/organizations/#{s.org.id}/booking-preview/#{page.id}"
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

  test "online booking publishes only the operator-reviewed owner revision and enforces iframe origins" do
    alias Ritmica.{Organizations, Publication, SiteAddresses}

    s = studio("stage-six-publication")
    org = s.org.id
    actor = s.operator.id
    {:ok, _} = Organizations.set_blocks(actor, org, [:online_booking, :group_classes])
    trainer = performer(s)
    shift(s, trainer)

    owner = staff_conn(s.owner, "site-owner@example.test")
    operator = work_conn(s.operator, "site-operator@example.test", "operator")
    editor = "/admin/organizations/#{org}/online-booking"
    site = "/operator/organizations/#{org}/site"

    {:ok, owner_view, _} = live(owner, editor)

    assert render_submit(owner_view, "save", %{"settings" => publication_settings("Студия A")}) =~
             "Черновик сохранён"

    assert {:ok, %{revision: 1}} = Publication.preview(s.owner.id, org)
    owner_view |> render_patch(editor <> "?tab=preview")
    assert render_submit(owner_view, "ready", %{"revision" => "1"}) =~ "Передано оператору"

    {:ok, operator_view, _} = live(operator, site)

    assert render_submit(operator_view, "claim", %{"kind" => "subdomain", "host" => s.org.slug}) =~
             s.org.slug

    assert {:ok, [address]} = SiteAddresses.list(actor, org)
    render_click(operator_view, "verify", %{"id" => "#{address.id}"})
    render_click(operator_view, "primary", %{"id" => "#{address.id}"})
    assert render_click(operator_view, "review", %{}) =~ "Студия A"

    render_patch(owner_view, editor)

    assert render_submit(owner_view, "save", %{"settings" => publication_settings("Студия B")}) =~
             "Черновик сохранён"

    assert render_submit(operator_view, "publish", %{"revision" => "1"}) =~ "Данные изменились"
    assert {:error, :not_found} = Publication.current(org)

    {:ok, _, _} = live(operator, site <> "/editor?tab=theme")

    {:ok, %{revision: 3}} =
      Publication.save_draft(actor, org, %{"origins" => ["https://studio.example"]}, 2)

    assert {:ok, _} = Publication.mark_ready(s.owner.id, org, 3)
    assert render_click(operator_view, "review", %{}) =~ "Студия B"
    {:ok, draft} = Publication.preview(s.owner.id, org)
    review = "/operator/organizations/#{org}/booking-preview/#{draft.id}?revision=3"
    assert has_element?(operator_view, ~s(#site-reviewed iframe[src="#{review}"]))
    assert html_response(get(operator, review), 200) =~ ~s(data-first-step="service")

    assert render_submit(operator_view, "publish", %{"revision" => "3"}) =~
             "Версия 1 опубликована"

    path = Publication.permanent_path(s.org.slug)
    page = build_conn() |> put_req_header("accept", "text/html") |> get(path)
    assert html_response(page, 200) =~ "Студия B"
    assert html_response(page, 200) =~ ~s(data-first-step="service")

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
            "starts_at" => DateTime.to_iso8601(moment(s, ~T[10:00:00]))
          }
        ]
      })

    assert %{"data" => [visit]} = json_response(booking, 200)
    assert Repo.get!(Ritmica.Scheduling.Booking, visit).branch_id == s.branch.id

    staff = account("Инструктор")
    grant(s.owner, s.org, staff, :performer, [s.branch])
    {:ok, _} = Ritmica.Catalog.link_performer_account(s.owner.id, org, trainer.id, staff.id)
    staff = staff_conn(staff, "site-trainer@example.test")
    journal = "/admin/organizations/#{org}/branches/#{s.branch.id}/journal?day=#{s.day}&view=list"
    assert {:ok, _, journal_html} = live(staff, journal)
    assert journal_html =~ "Мой график"
    assert journal_html =~ "Публичный клиент"

    assert render_click(operator_view, "unpublish", %{}) =~ "Форма снята с публикации"
    assert html_response(build_conn() |> put_req_header("accept", "text/html") |> get(path), 404)

    assert render_click(operator_view, "version-preview", %{"id" => "#{version}"}) =~ "Студия B"

    assert render_click(operator_view, "rollback", %{"id" => "#{version}"}) =~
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
    editor = "/admin/organizations/#{org}/online-booking"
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
    assert render_submit(view, "ready", %{"revision" => "2"}) =~ "Передано оператору"

    operator_conn = work_conn(s.operator, "forms-operator@example.test", "operator")
    {:ok, release, _} = live(operator_conn, "/operator/organizations/#{org}/site?form=#{page.id}")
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

    admin = account("Администратор")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    admin_conn = staff_conn(admin, "forms-admin@example.test")
    {:ok, admin_view, admin_html} = live(admin_conn, editor)
    assert admin_html =~ "Запись на Арбате"
    refute admin_html =~ "Запись на Соколе"
    refute has_element?(admin_view, "#publication-settings")
    assert has_element?(admin_view, "#publication-link[value$='?branch_id=#{s.branch.id}']")
    assert {:error, :forbidden} = Publication.publish(admin.id, org, page.id, 2, "forged")

    render_patch(admin_view, editor <> "?form=#{custom.id}")
    refute has_element?(admin_view, "#publication-links")
    refute render(admin_view) =~ "Запись на Соколе"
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

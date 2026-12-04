defmodule Ritmica.PublicationWorkplaceTest do
  use Ritmica.DataCase, async: false
  import Plug.Conn, only: [put_req_header: 3, get_resp_header: 2]
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2, work_conn: 3]

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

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
    assert render_submit(operator_view, "publish", %{"revision" => "3"}) =~ "Версия опубликована"

    path = Publication.permanent_path(s.org.slug)
    page = build_conn() |> put_req_header("accept", "text/html") |> get(path)
    assert html_response(page, 200) =~ "Студия B"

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

    assert render_click(operator_view, "unpublish", %{}) =~ "Сайт снят с публикации"
    assert html_response(build_conn() |> put_req_header("accept", "text/html") |> get(path), 404)

    assert render_click(operator_view, "version-preview", %{"id" => "#{version}"}) =~ "Студия B"

    assert render_click(operator_view, "rollback", %{"id" => "#{version}"}) =~
             "Версия восстановлена"

    assert html_response(build_conn() |> put_req_header("accept", "text/html") |> get(path), 200) =~
             "Студия B"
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

defmodule Ritmica.StageFiveAuditTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Plug.Conn
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [work_conn: 3, staff_conn: 2, capture_workplace_mail: 0]
  alias Ritmica.{ClientLogin, Publication}
  alias Ritmica.Scheduling.Journal

  @endpoint RitmicaWeb.Endpoint

  defmodule CallAdapter do
    def start(:call, _, _, _, _), do: {:ok, %{}, %{action: "call"}}
    def verify(:call, _, _, _), do: {:ok, :confirmed}
  end

  test "operator returns from a filtered organization and opens every editor tab" do
    capture_workplace_mail()
    s = studio("audit-five-selected")
    business(s.operator, "audit-five-other")
    conn = work_conn(s.operator, "audit-operator@example.test", "operator")
    {:ok, list, _} = live(conn, "/operator")
    render_change(element(list, "#operator-search"), %{q: "selected"})
    assert_patch(list)
    assert has_element?(list, "a", s.org.name)
    refute has_element?(list, "a", "audit-five-other")
    id = s.org.id
    card = "/operator/organizations/#{id}"
    {:ok, view, _} = list |> element("a", s.org.name) |> render_click() |> follow_redirect(conn)

    for tab <- ~w(contacts access blocks overview contacts) do
      view |> element("nav a[href*='tab=#{tab}'][href*='return_q=selected']") |> render_click()
      assert assert_patch(view) =~ "return_q=selected"
    end

    fields = %{contact_name: "Дежурный", email: "audit-contact@example.test"}
    assert render_submit(form(view, "#operator-contacts", fields)) =~ "Сохранено."
    assert has_element?(view, "input[value='Дежурный']")

    {:ok, back, _} =
      view |> element("a", "К организациям") |> render_click() |> follow_redirect(conn)

    refute has_element?(back, "a", "audit-five-other")
    assert has_element?(back, "input[name=q][value=selected]")
    assert has_element?(back, "a", "Сбросить")

    {:ok, restored, _} = live(conn, "/operator?q=selected")
    assert has_element?(restored, "input[name=q][value=selected]")
    refute has_element?(restored, "a", "audit-five-other")

    {:ok, direct, _} = live(conn, card)
    assert has_element?(direct, "a[href='/operator']", "К организациям")

    {:ok, blocks, _} = live(conn, card <> "?tab=blocks")

    assert render_submit(blocks, "preview-blocks", %{"blocks" => ["online_booking", "payments"]}) =~
             "Подтвердить изменения"

    assert render_click(element(blocks, "button", "Подтвердить изменения")) =~ "Сохранено."
    {:ok, stores, _} = live(conn, card <> "/payment-stores")

    store = %{
      provider: "yookassa",
      account_ref: "505",
      secret_ref: "RITMICA_PAYMENT_SECRET_TEST",
      mode: "test",
      fiscal: "manual"
    }

    invalid = %{store | account_ref: "505A"}
    render_submit(form(stores, "#finance-register-store", %{values: invalid}))

    assert has_element?(
             stores,
             "#finance-register-store [role=alert]",
             "Введите от 1 до 30 цифр."
           )

    assert has_element?(
             stores,
             "#finance-register-store input[value='505A'][aria-invalid=true][aria-describedby]"
           )

    assert has_element?(stores, "#finance-register-store input[value='yookassa']")
    assert has_element?(stores, "input[value='505A']")

    assert render_submit(form(stores, "#finance-register-store", %{values: store})) =~
             "Операция сохранена."

    {:ok, reopened_stores, _} = live(conn, card <> "/payment-stores")
    assert has_element?(reopened_stores, ".finance-line", "№505")

    performer(s)
    {:ok, _} = Publication.save_draft(s.owner.id, id, %{"paths" => ["service_first"]})
    {:ok, site, _} = live(conn, card <> "/site")
    render_click(element(site, "#site-review"))
    assert has_element?(site, "#site-reviewed .booking-stage h2", "Выберите услугу")
    assert has_element?(site, "#site-reviewed .booking-choice", s.service.name)

    owner = staff_conn(s.owner, "audit-owner@example.test")

    for {role_conn, editor, extra} <- [
          {conn, card <> "/site/editor", ["layout"]},
          {owner, "/admin/organizations/#{id}/online-booking", []}
        ],
        tab <- ~w(scenario fields login theme links preview) ++ extra do
      {:ok, editor_view, _} = live(role_conn, editor <> "?tab=#{tab}")
      assert has_element?(editor_view, "nav.admin-tabs a[aria-current=page][href*='tab=#{tab}']")
    end
  end

  test "confirmed client books, moves, cancels and repeats via the public routes" do
    old = Application.get_env(:ritmica, :client_login_adapter)

    on_exit(fn ->
      if old,
        do: Application.put_env(:ritmica, :client_login_adapter, old),
        else: Application.delete_env(:ritmica, :client_login_adapter)
    end)

    Application.put_env(:ritmica, :client_login_adapter, CallAdapter)
    s = studio("audit-five-client")
    trainer = performer(s)
    shift(s, trainer)
    public!(s)
    slug = s.org.slug
    {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{"contact_required" => true})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)
    {:ok, flow} = ClientLogin.begin(slug, %{})
    {:ok, call} = ClientLogin.start(slug, flow.token, :call, %{"phone" => "+79990000505"})

    {:ok, %{contact_verified: true}} =
      ClientLogin.verify(slug, flow.token, :call, call.state, %{})

    path = "/public/#{slug}/form/bookings"
    conn = put_req_header(build_conn(), "authorization", "Bearer " <> flow.token)

    command = fn suffix, key, payload ->
      conn |> put_req_header("idempotency-key", key) |> post(path <> suffix, payload)
    end

    slot = fn time ->
      %{
        branch_id: s.branch.id,
        performer_id: trainer.id,
        service_id: s.service.id,
        starts_at: DateTime.to_iso8601(moment(s, time))
      }
    end

    book = fn key, time -> command.("", key, %{name: "Аудит", requests: [slot.(time)]}) end

    states = fn ->
      {:ok, rows} = Journal.list(s.owner.id, s.org.id, s.branch.id, s.day, :day)
      Map.new(rows, &{&1.booking.id, &1.booking.status})
    end

    assert %{"data" => [first]} = json_response(book.("initial", ~T[10:00:00]), 200)
    assert states.()[first] == :confirmed
    assert %{"error" => "unavailable"} = json_response(book.("busy", ~T[10:00:00]), 409)

    assert %{"data" => [moved]} =
             json_response(
               command.("/#{first}/reschedule", "move", %{selection: slot.(~T[12:00:00])}),
               200
             )

    assert states.()[moved] == :confirmed

    assert %{"data" => [^moved]} =
             json_response(command.("/#{moved}/cancel", "cancel", %{reason: "Проверка"}), 200)

    assert states.()[moved] == :cancelled

    assert %{"data" => %{"service_id" => service, "branch_id" => branch}} =
             json_response(get(conn, path <> "/#{moved}/repeat"), 200)

    assert service == s.service.id and branch == s.branch.id
    assert %{"data" => [again]} = json_response(book.("repeat", ~T[14:00:00]), 200)
    assert states.()[again] == :confirmed
    assert %{"data" => history} = json_response(get(conn, path), 200)
    assert Enum.sort(Enum.map(history, & &1["id"])) == Enum.sort([first, moved, again])
  end
end

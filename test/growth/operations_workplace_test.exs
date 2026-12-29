defmodule Ritmica.OperationsWorkplaceTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "only a complete phone is required to add a customer" do
    s = studio("phone-only")
    conn = staff_conn(s.owner, "phone-only@example.test")
    path = RitmicaWeb.OperationsNavigation.path(s.org.id, :clients, s.branch.id, %{"new" => "1"})
    {:ok, view, _} = live(conn, path)

    assert has_element?(
             view,
             "#customer-editor-phone[required][value='+7'][maxlength='12'][inputmode=numeric]"
           )

    refute has_element?(view, "#customer-editor input[name=name][required]")

    for phone <- ["", "+7", "+7999000112", "+799900011222", "+7999000112x"] do
      render_submit(element(view, "#customer-editor"), %{"phone" => phone})
      assert has_element?(view, "#customer-editor-phone[aria-invalid=true]")
    end

    phone = "+79990001122"
    render_submit(element(view, "#customer-editor"), %{"phone" => phone})
    assert Repo.get_by!(Ritmica.Customers.Customer, phone: phone).name == "Без имени"
  end

  test "missing parent falls back one frame without forwarding arbitrary URLs" do
    alias RitmicaWeb.{OperationsNavigation, EntityTrail}
    s = studio("missing-parent")
    org = s.org.id
    conn = staff_conn(s.owner, "missing-parent@example.test")
    source = "/panel/companies/#{org}/locations/#{s.branch.id}/journal?day=#{s.day}"
    trail = EntityTrail.push(s.owner.id, org, source, %{})

    card =
      OperationsNavigation.path(org, :clients, s.branch.id, Map.put(trail, "client", 999_999_999))

    assert {:error, {:live_redirect, %{to: ^source}}} = live(conn, card)

    bad =
      OperationsNavigation.path(org, :clients, s.branch.id, %{
        "client" => 999_999_999,
        "via" => "https://example.org",
        "q" => "missing"
      })

    list = OperationsNavigation.path(org, :clients, s.branch.id, %{"q" => "missing"})
    assert {:error, {:live_redirect, %{to: ^list}}} = live(conn, bad)
    assert {:ok, view, _} = live(conn, list)
    refute has_element?(view, "#customer-card")
  end

  defmodule WaitSMSAdapter do
    def send(:sms, message) do
      Kernel.send(self(), {:wait_sms, message})
      {:accepted, "wait-sms-test"}
    end

    def status(:sms, _, "wait-sms-test"), do: :delivered
  end

  test "customer operations respect the contact boundary and return from a visit" do
    alias Ritmica.{Bookings, Customers}
    alias RitmicaWeb.OperationsNavigation

    s = studio("stage-four-clients")
    trainer = performer(s)
    shift(s, trainer)
    admin = account("Front desk")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    alternate = add_branch(s, "Other branch")

    {:ok, hidden} =
      Customers.create(s.owner.id, s.org.id, alternate.id, %{
        name: "Hidden client",
        phone: "+79991111111"
      })

    {:ok, [visit]} =
      Bookings.book(s.owner.id, s.org.id, "client-history", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), trainer)
      ])

    base = OperationsNavigation.path(s.org.id, :clients, s.branch.id)
    conn = staff_conn(admin, "desk-clients@example.test")
    {:ok, view, html} = live(conn, base)
    assert html =~ s.customer.name
    refute html =~ s.customer.phone
    refute html =~ "Hidden client"
    refute has_element?(view, "a", "Обмен с Excel")

    assert {:ok, _, denied} =
             live(
               conn,
               OperationsNavigation.path(s.org.id, :clients, alternate.id, %{
                 "client" => hidden.id
               })
             )

    assert denied =~ "Выберите доступную локацию"
    refute denied =~ hidden.name
    refute denied =~ hidden.phone

    assert render_change(element(view, "#customer-search"), %{"query" => s.customer.phone}) =~
             "Клиенты не найдены"

    assert render_change(element(view, "#customer-search"), %{"query" => s.customer.name}) =~
             s.customer.name

    assert {:ok, view, _} = live(conn, "#{base}&client=#{s.customer.id}&tab=notes")

    assert render_submit(element(view, "#customer-note"), %{"body" => "   "}) =~ "5000"
    assert has_element?(view, "#customer-note textarea[aria-invalid=true][aria-describedby]")

    assert render_submit(element(view, "#customer-note"), %{"body" => "Prefers mornings"}) =~
             "Prefers mornings"

    assert {:ok, other, _} = live(conn, "#{base}&client=#{s.customer.id}&tab=notes")
    render_click(element(other, "#customer-card [phx-click=edit]"))
    render_click(element(view, "#customer-card [phx-click=edit]"))
    assert render_submit(element(view, "#customer-note"), %{"body" => "New time"}) =~ "New time"
    assert render_submit(element(other, "#customer-note"), %{"body" => "Mine"}) =~ "уже изменили"
    assert has_element?(other, "#customer-note textarea[aria-invalid=true]", "Mine")
    assert has_element?(other, "#customer-card article", "New time")
    render_click(element(view, "#customer-card [phx-click=delete]"))
    refute render(view) =~ "New time"

    assert {:ok, card, _} = live(conn, "#{base}&client=#{s.customer.id}")

    assert {:error, {:live_redirect, %{to: visit_path}}} =
             render_click(element(card, "a", "К записи"))

    assert visit_path =~ "/visits/#{visit}?via="
    assert {:ok, panel, _} = live(conn, visit_path)

    assert has_element?(
             panel,
             "#visit-sheet a[aria-label='Закрыть визит'][href='#{OperationsNavigation.path(s.org.id, :clients, s.branch.id, %{"client" => s.customer.id})}']"
           )

    edit_path = "#{base}&client=#{s.customer.id}&tab=edit"
    assert {:ok, editor, _} = live(conn, edit_path)
    assert {:ok, stale, _} = live(conn, edit_path)
    render_submit(element(editor, "#customer-editor"), %{"name" => "Updated by first editor"})

    assert_patch(
      editor,
      OperationsNavigation.path(s.org.id, :clients, s.branch.id, %{"client" => s.customer.id})
    )

    html = render_submit(element(stale, "#customer-editor"), %{"name" => "Unsaved draft"})
    assert html =~ "Карточку изменили в другом окне"
    assert html =~ "Updated by first editor"
    assert html =~ "Unsaved draft"

    assert {:ok, %{name: "Updated by first editor"}} =
             Customers.get(s.owner.id, s.org.id, s.customer.id)

    assert {:ok, _view, denied} = live(conn, "#{base}&exchange=1")
    assert denied =~ "Операция недоступна"
  end

  test "customer editor keeps invalid input and restores the filtered list through a visit" do
    alias Ritmica.{Bookings, Customers}
    alias RitmicaWeb.OperationsNavigation

    s = studio("customer-card-context")
    trainer = performer(s)
    shift(s, trainer)

    {:ok, other} =
      Customers.create(s.owner.id, s.org.id, s.branch.id, %{
        name: "Client Two",
        phone: "+79991234568"
      })

    {:ok, [visit]} =
      Bookings.book(s.owner.id, s.org.id, "customer-card-context", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), trainer)
      ])

    scope = %{"q" => "Client"}

    path = fn params ->
      OperationsNavigation.path(s.org.id, :clients, s.branch.id, Map.merge(scope, params))
    end

    conn = staff_conn(s.owner, "customer-card-context@example.test")
    {:ok, view, _} = live(conn, path.(%{}))
    render_click(element(view, "#client-#{s.customer.id} .ops-client-link"))
    card_path = path.(%{"client" => s.customer.id})
    assert_patch(view, card_path)

    assert {:error, {:live_redirect, %{to: visit_path}}} =
             render_click(element(view, "#customer-card a", "К записи"))

    assert visit_path =~ "/visits/#{visit}?"
    {:ok, journal, _} = live(conn, visit_path)

    assert has_element?(
             journal,
             "#visit-sheet a[aria-label='Закрыть визит'][href='#{card_path}']"
           )

    {:ok, view, _} = live(conn, card_path)
    render_click(element(view, "#customer-card a", "Данные клиента"))
    assert_patch(view, path.(%{"client" => s.customer.id, "tab" => "edit"}))
    assert has_element?(view, "#customer-editor input[name=phone][value='#{s.customer.phone}']")

    render_submit(element(view, "#customer-editor"), %{
      "name" => "Abandoned draft",
      "phone" => "invalid phone"
    })

    assert has_element?(view, "#customer-editor input[name=name][value='Abandoned draft']")
    assert has_element?(view, "#customer-editor input[name=phone][aria-invalid=true]")

    render_submit(element(view, "#customer-editor"), %{"name" => "Client", "phone" => other.phone})

    assert has_element?(view, "ritmica-toast", "Клиент с таким номером уже существует.")

    render_patch(view, path.(%{"client" => other.id, "tab" => "edit"}))
    assert has_element?(view, "#customer-editor input[name=name][value='Client Two']")
    refute has_element?(view, "#customer-editor input[aria-invalid=true]")

    render_patch(view, path.(%{"client" => s.customer.id, "tab" => "edit"}))
    render_submit(element(view, "#customer-editor"), %{"name" => "Client Updated"})
    assert_patch(view, card_path)
    assert has_element?(view, "h1", "Клиентская база · #{s.branch.name}")
    assert has_element?(view, "#customer-card", "Client Updated")

    render_click(element(view, "#customer-card a", "К клиентской базе"))
    assert_patch(view, path.(%{}))
    assert has_element?(view, "#customer-search input[value=Client]")
    assert has_element?(view, "#client-#{s.customer.id}", "Client Updated")
    assert has_element?(view, "#client-#{other.id}", "Client Two")
  end

  test "funnel keeps the list filters and visit context independently of the manual stage" do
    alias Ritmica.{Bookings, CRM, Customers, Organizations}
    alias RitmicaWeb.{GrowthNavigation, OperationsNavigation}

    s = studio("client-funnel-source")
    org = s.org.id
    branch = s.branch.id
    actor = s.owner.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:crm])
    {:ok, _} = CRM.move_stage(actor, org, s.customer.id, "lost")
    trainer = performer(s)
    shift(s, trainer)

    {:ok, [booking]} =
      Bookings.book(actor, org, "client-funnel-source", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), trainer)
      ])

    conn = staff_conn(s.owner, "client-funnel-source@example.test")
    origin = %{"q" => "Client", "sort" => "name"}
    clients = OperationsNavigation.path(org, :clients, branch, origin)
    crm_origin = OperationsNavigation.crm_origin(origin)
    funnel = GrowthNavigation.path(org, :funnel, branch, crm_origin)

    {:ok, list, _} = live(conn, clients)
    refute has_element?(list, "#clients-segments")
    refute has_element?(list, "#clients-funnel")
    assert has_element?(list, "#customer-search #clients-more-menu a", "Обмен с Excel")
    assert has_element?(list, "#client-open-#{s.customer.id}[aria-haspopup=dialog]")
    render_click(element(list, "#client-edit-#{s.customer.id}"))
    assert has_element?(list, "#customer-edit-dialog")
    assert has_element?(list, "#customer-search")
    {:ok, view, _} = live(conn, funnel)

    assert has_element?(view, "#funnel-booked .funnel-comparison", "100% от «В базе» (1)")
    assert has_element?(view, "#funnel-repeat .funnel-comparison", "Доля не рассчитывается")
    assert has_element?(view, "#funnel-visited .funnel-comparison", "0% от «Записались» (1)")
    assert has_element?(view, "#funnel-booked .work-hint", "За всё время")
    assert has_element?(view, "#funnel-basis-booked", "Есть хотя бы одна запись без отмены.")

    render_click(element(view, "#funnel-booked"))
    selected = URI.decode_query(URI.parse(funnel).query) |> Map.put("stage", "booked")
    selected = GrowthNavigation.path(org, :funnel, branch, selected)
    assert_patch(view, selected)

    render_change(element(view, "#funnel-tools"), %{"name" => "Client", "sort" => "name"})
    scope = Map.merge(crm_origin, %{"name" => "Client", "sort" => "name", "stage" => "booked"})
    filtered = GrowthNavigation.path(org, :funnel, branch, scope)
    assert_patch(view, filtered)

    render_click(element(view, "#client-open-#{s.customer.id}"))
    assert has_element?(view, "#customer-card")
    assert {:ok, %{stage: "lost"}} = Customers.get(actor, org, s.customer.id)
    render_click(element(view, "#customer-card nav a", "Визиты"))

    {:error, {:live_redirect, %{to: visit_path}}} =
      render_click(element(view, "#customer-card a", "К записи"))

    assert visit_path =~ "/visits/#{booking}?"
    {:ok, visit, _} = live(conn, visit_path)

    {:ok, view, _} =
      visit |> element("a", "Вернуться к клиенту") |> render_click() |> follow_redirect(conn)

    assert has_element?(view, "#customer-card h3", "История визитов")
    render_click(element(view, "#customer-card a", "К воронке"))
    assert_patch(view, filtered)
    assert has_element?(view, "#funnel-search[value=Client]")
    assert has_element?(view, "#funnel-booked[aria-current=true]")

    assert {:ok, list, _} =
             view
             |> element(".admin-page-heading a[aria-label='К клиентской базе']")
             |> render_click()
             |> follow_redirect(conn, clients)

    assert has_element?(list, "#customer-query[value=Client]")
  end

  test "an old customer link cannot reveal a customer from another location" do
    alias Ritmica.Customers
    alias RitmicaWeb.OperationsNavigation

    s = studio("old-customer-link")
    other = add_branch(s, "Other location")

    {:ok, hidden} =
      Customers.create(s.owner.id, s.org.id, other.id, %{
        name: "Other location client",
        phone: "+79991234561"
      })

    desk = account("Reception")
    grant(s.owner, s.org, desk, :admin, [s.branch])
    conn = staff_conn(desk, "old-customer-link@example.test")

    path = fn filters ->
      OperationsNavigation.path(s.org.id, :clients, s.branch.id, filters)
    end

    search = %{"q" => "Client", "sort" => "name"}
    {:ok, view, html} = live(conn, path.(Map.put(search, "client", hidden.id)))
    assert html =~ "Карточка клиента недоступна."
    refute html =~ hidden.name
    refute html =~ hidden.phone
    refute has_element?(view, "#customer-card")
    assert has_element?(view, "#client-open-#{s.customer.id}")
    render_click(element(view, ".work-alert a", "К клиентской базе"))
    assert_patch(view, path.(search))
    assert has_element?(view, "#customer-query[value=Client]")
    refute has_element?(view, "#clients-funnel")
  end

  test "registries restore each URL, paginate and scope direct details" do
    alias Ritmica.{Audit, Bookings, Notifications, Repo}
    alias Ritmica.Notifications.Delivery
    alias Ritmica.Scheduling.Event
    alias RitmicaWeb.OperationsNavigation

    local = studio("local-registry")
    foreign = studio("foreign-registry")
    date = DateTime.utc_now()

    visits =
      for s <- [local, foreign] do
        trainer = performer(s)
        shift(s, trainer)

        {:ok, [booking]} =
          Bookings.book(s.owner.id, s.org.id, "registry", s.customer.id, [
            selection(s, moment(s, ~T[10:00:00]), trainer)
          ])

        {:ok, rule} = Notifications.configure(s.owner.id, s.org.id, :confirmed, :email, true)

        events =
          for _ <- 1..if(s == local, do: 101, else: 1) do
            %{
              organization_id: s.org.id,
              booking_id: booking,
              kind: :confirmed,
              initiative: :staff,
              inserted_at: date
            }
          end

        {_, events} = Repo.insert_all(Event, events, returning: [:id])

        deliveries =
          Enum.map(
            events,
            &%{
              rule_id: rule.id,
              event_id: &1.id,
              status: :delivered,
              due_at: date,
              email_recipient: "#{s.org.slug}@example.test",
              inserted_at: date,
              updated_at: date
            }
          )

        {_, rows} = Repo.insert_all(Delivery, deliveries, returning: [:id])
        rows
      end

    [local_deliveries, [%{id: foreign_delivery}]] = visits
    [%{id: oldest_delivery} | _] = Enum.sort_by(local_deliveries, & &1.id)
    {:ok, invalid_audit} = Audit.record(foreign.owner.id, foreign.org.id, "foreign.event")

    {51, _} =
      Repo.insert_all(
        Audit,
        for _ <- 1..51 do
          %{
            organization_id: local.org.id,
            actor_id: local.owner.id,
            action: "registry.local",
            inserted_at: date
          }
        end
      )

    url = fn section, params ->
      OperationsNavigation.path(local.org.id, section, local.branch.id, params)
    end

    audit = url.(:audit, %{"action" => "registry.local"})
    today = date |> DateTime.to_date() |> Date.to_iso8601()
    delivery = url.(:notifications, %{"channel" => "email", "from" => today, "to" => today})
    conn = staff_conn(local.owner, "registry-owner@example.test")
    {:ok, view, _} = live(conn, audit)

    assert has_element?(view, ".audit-feed + .audit-paging #audit-pages nav")

    assert [_] =
             LazyHTML.from_fragment(render(view))
             |> LazyHTML.query(".table-pagination")
             |> Enum.to_list()

    assert has_element?(view, "#audit-size input[checked][value='30']")

    assert length(
             LazyHTML.query(LazyHTML.from_fragment(render(view)), "[id^=operation-audit-]")
             |> Enum.to_list()
           ) == 30

    render_click(element(view, "#audit-pages-nav-next"))
    assert_patch(view)
    assert has_element?(view, "#audit-pages [aria-current=page]", "2")
    render_change(element(view, "#audit-size-form"), %{"size" => "100"})
    resized = assert_patch(view)
    assert resized =~ "action=registry.local"
    refute resized =~ "before="
    refute has_element?(view, "#audit-pages nav")

    assert length(
             LazyHTML.query(LazyHTML.from_fragment(render(view)), "[id^=operation-audit-]")
             |> Enum.to_list()
           ) == 51

    render_change(element(view, "#audit-size-form"), %{"size" => "50"})
    assert_patch(view)

    assert length(
             LazyHTML.query(LazyHTML.from_fragment(render(view)), "[id^=operation-audit-]")
             |> Enum.to_list()
           ) == 50

    assert has_element?(view, "#audit-pages .table-page-gap svg")
    render_click(element(view, "#audit-pages-nav-next", "Далее"))
    audit_end = assert_patch(view)
    assert has_element?(view, "#audit-pages [aria-current=page]", "2")
    render_click(element(view, "#audit-pages-nav-prev"))
    assert_patch(view)
    assert has_element?(view, "#audit-pages [aria-current=page]", "1")
    refute has_element?(view, "#audit-pages .table-page-gap")
    render_click(element(view, "#audit-pages-nav-page-2"))
    assert_patch(view, audit_end)
    assert has_element?(view, "[id^=operation-audit-]", "Без объекта")
    refute has_element?(view, "[id^=operation-audit-]", "registry.local")
    refute has_element?(view, "#audit-pages-nav-next", "Далее")

    render_click(element(view, ~s([role="group"][aria-label="Клиенты"] a), "Уведомления"))
    assert has_element?(view, ".admin-page-heading", "Уведомления")
    assert_patch(view, url.(:notifications, %{}))
    render_submit(element(view, "#delivery-filter"), %{"channel" => "email"})
    assert_patch(view, delivery)

    for _ <- 1..2 do
      assert Enum.count(
               LazyHTML.query(
                 LazyHTML.from_fragment(render(view)),
                 ".ops-items li[id^=delivery-]"
               )
             ) == 30

      render_click(element(view, "#delivery-pages-nav-next"))
      assert_patch(view)
    end

    render_click(element(view, "#delivery-pages-nav-next", "Далее"))
    delivery_end = assert_patch(view)
    assert has_element?(view, "#delivery-#{oldest_delivery}")
    refute has_element?(view, "#delivery-pages-nav-next", "Далее")

    render_click(element(view, "#delivery-#{oldest_delivery} a"))
    detail = assert_patch(view)
    assert {:ok, direct, _} = live(conn, detail)
    assert has_element?(direct, "#delivery-detail", "local-registry@example.test")
    render_click(element(view, "#delivery-source-rule"))
    assert assert_patch(view) =~ "rule=confirmed"
    render_click(element(view, "#notify-return-delivery"))
    assert_patch(view, detail)
    render_click(element(view, "#delivery-detail a", "К доставкам"))
    assert_patch(view, delivery_end)
    assert has_element?(view, "#work-sidebar-nav a[href*='/settings?']", "Настройки")
    {:ok, view, _} = live(conn, audit_end)
    assert has_element?(view, "header h1", "Служебные настройки")

    assert has_element?(
             view,
             "#branch-settings-tabs a:only-child[aria-current=page]",
             "История изменений"
           )

    refute has_element?(view, "header a", "Назад к настройкам")
    assert has_element?(view, "#audit-action [role=combobox]")
    render_click(element(view, "[id^=operation-audit-] a"))
    audit_detail = assert_patch(view)
    assert {:ok, direct, _} = live(conn, audit_detail)
    assert has_element?(direct, "#audit-detail", "Без объекта")

    render_patch(view, url.(:audit, %{"record" => "audit:#{invalid_audit.id}"}))
    assert has_element?(view, "#audit-detail", "Объект недоступен.")
    render_patch(view, url.(:audit, %{"action" => "registry.empty"}))
    assert render(view) =~ "Операций по выбранным условиям нет."

    render_patch(view, url.(:notifications, %{"record" => "delivery:#{foreign_delivery}"}))
    assert has_element?(view, "#delivery-detail", "Объект недоступен.")
    refute render(view) =~ "foreign-registry@example.test"
    render_patch(view, url.(:notifications, %{"channel" => "sms"}))
    assert has_element?(view, ".notification-empty", "Нет доставок по выбранным условиям")

    admin = account("Notifications desk")
    grant(local.owner, local.org, admin, :admin, [local.branch])

    {:ok, _} =
      Ritmica.Identity.delegate_notifications(local.owner.id, local.org.id, admin.id, true)

    admin_conn = staff_conn(admin, "registry-admin@example.test")
    assert {:ok, restricted, html} = live(admin_conn, detail)
    assert has_element?(restricted, "#delivery-detail", "Доставлено")
    refute html =~ "local-registry@example.test"
    # At the fourth boundary the remaining 11 notifications precede the first 19 invitations.
    trainer = performer(local, "Waitlist")

    {:ok, entry} =
      Ritmica.Waitlist.add(local.owner.id, local.org.id, %{
        branch_id: local.branch.id,
        service_id: local.service.id,
        customer_id: local.customer.id,
        from_date: local.day,
        to_date: local.day
      })

    {33, sms} =
      Repo.insert_all(
        Ritmica.Waitlist.Invitation,
        for(
          _ <- 1..33,
          do: %{
            entry_id: entry.id,
            performer_id: trainer.id,
            starts_at: date,
            requested_at: date,
            delivery_status: "delivered",
            token_hash: :crypto.strong_rand_bytes(32)
          }
        ),
        returning: [:id]
      )

    assert {:ok, organizations} = Ritmica.Organizations.list_for_account(local.owner.id)
    owner_org = Enum.find(organizations, &(&1.id == local.org.id))

    load = fn cursor ->
      {:ok, result} =
        RitmicaWeb.OperationsLive.DeliveryRegistry.load(
          local.owner.id,
          %{local | org: owner_org},
          Map.put(Map.new(cursor, fn {k, v} -> {k, to_string(v)} end), "status", "delivered")
        )

      result
    end

    {pages, nil} =
      Enum.map_reduce(1..5, %{}, fn _, cursor ->
        page = load.(cursor)
        {page, page.delivery_next}
      end)

    assert Enum.map(pages, &{length(&1.delivery), length(&1.wait_sms)}) == [
             {30, 0},
             {30, 0},
             {30, 0},
             {11, 19},
             {0, 14}
           ]

    assert Enum.flat_map(pages, & &1.wait_sms) |> Enum.map(& &1.id) ==
             Enum.reverse(Enum.map(sms, & &1.id))

    assert Enum.flat_map(pages, & &1.delivery) |> Enum.map(& &1.id) ==
             Enum.reverse(Enum.map(local_deliveries, & &1.id))

    assert load.(Enum.at(pages, 2).delivery_next) == Enum.at(pages, 3)
  end

  test "Excel import restores mixed row results and repeats the same operation" do
    alias Ritmica.{Audit, DataExchange}
    alias RitmicaWeb.OperationsNavigation

    s = studio("stage-four-exchange")
    conn = staff_conn(s.owner, "exchange-owner@example.test")
    path = OperationsNavigation.path(s.org.id, :clients, s.branch.id, %{"exchange" => "1"})
    {:ok, view, _} = live(conn, path)

    assert render_submit(element(view, "#import-workbook")) =~
             "Выберите корректный файл .xlsx."

    {:ok, bytes} =
      DataExchange.workbook(:customers, [["Imported", "+79991230000"], ["Broken", "no"]])

    upload_workbook(view, bytes)
    render_submit(element(view, "#import-workbook"))
    operation_path = assert_patch(view)
    operation = URI.decode_query(URI.parse(operation_path).query)["operation"]
    assert render(view) =~ "Операция импорта открыта."

    upload_workbook(view, bytes)
    render_submit(element(view, "#import-workbook"))
    assert_patch(view, operation_path)
    assert length(all_enqueued(worker: DataExchange.Worker)) == 1

    assert :ok = DataExchange.process(s.org.id, String.to_integer(operation))
    assert render_click(element(view, "#import-result button")) =~ "Успешно: 1, с ошибками: 1"
    assert {:ok, view, html} = live(conn, operation_path)
    assert html =~ "Успешно: 1, с ошибками: 1"
    assert html =~ "Введите корректный телефон"

    upload_workbook(view, bytes)
    render_submit(element(view, "#import-workbook"))
    assert_patch(view, operation_path)
    assert Repo.aggregate(DataExchange.Record, :count) == 1
    assert Repo.get!(DataExchange.Record, operation).branch_id == s.branch.id
    assert length(all_enqueued(worker: DataExchange.Worker)) == 1
    render_click(element(view, "button", "Подготовить файл"))

    href =
      view
      |> element("a", "Скачать .xlsx")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("a")
      |> LazyHTML.attribute("href")
      |> List.first()

    assert conn |> get(href) |> response(200) |> byte_size() > 0

    assert Repo.get_by!(Audit, action: "xlsx.import_started").subject_id ==
             String.to_integer(operation)

    {:ok, _audit, html} = live(conn, OperationsNavigation.path(s.org.id, :audit, s.branch.id))
    assert html =~ "Скачивание файла"
    assert html =~ "Импорт Excel"

    other_branch = add_branch(s)

    other_path =
      OperationsNavigation.path(s.org.id, :clients, other_branch.id, %{"exchange" => "1"})

    upload_workbook(view, bytes)
    html = render_patch(view, "#{other_path}&operation=#{operation}")
    assert html =~ "Объект недоступен."
    refute html =~ "customers.xlsx"
    refute has_element?(view, "a", "Скачать .xlsx")
    refute html =~ "Успешно: 1"
  end

  test "Excel downloads and direct URLs enforce branch and contact access" do
    alias Ritmica.DataExchange
    alias RitmicaWeb.OperationsNavigation

    s = studio("exchange-permissions")
    other = add_branch(s)
    admin = account("Front desk")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    conn = staff_conn(admin, "scoped-exchange@example.test")

    {:ok, _view, html} =
      live(conn, OperationsNavigation.path(s.org.id, :visit_exchange, s.branch.id))

    assert html =~ "Начать импорт"

    {:ok, _view, html} =
      live(conn, OperationsNavigation.path(s.org.id, :visit_exchange, other.id))

    assert html =~ "Выберите доступную локацию."
    refute html =~ "Начать импорт"

    assert {:error, :forbidden} =
             DataExchange.prepare_export(admin.id, s.org.id, s.branch.id, :customers)

    {:ok, export} = DataExchange.prepare_export(s.owner.id, s.org.id, s.branch.id, :customers)
    assert conn |> get("/panel/companies/#{s.org.id}/exports/#{export}") |> response(404)
  end

  test "free-window preview rejects a selected time that was booked elsewhere" do
    alias Ritmica.Bookings
    alias RitmicaWeb.OperationsNavigation

    s = studio("stage-four-windows")
    other_branch = add_branch(s)
    trainer = performer(s)
    shift(s, trainer)
    conn = staff_conn(s.owner, "windows-owner@example.test")
    {:ok, view, _} = live(conn, OperationsNavigation.path(s.org.id, :windows, s.branch.id))

    opts = %{
      "day" => Date.to_iso8601(s.day),
      "service_id" => to_string(s.service.id),
      "performer_id" => to_string(trainer.id)
    }

    render_submit(element(view, "#window-filters"), opts)

    filtered =
      OperationsNavigation.path(s.org.id, :windows, s.branch.id, %{
        "day" => opts["day"],
        "service" => s.service.id,
        "performer" => trainer.id
      })

    assert_patch(view, filtered)

    desk = account("Windows desk")
    grant(s.owner, s.org, desk, :admin, [s.branch])
    {:ok, stale, _} = live(staff_conn(desk, "stale-window@example.test"), filtered)

    starts = moment(s, ~T[10:00:00])
    selected = "#{trainer.id}:#{s.service.id}:#{DateTime.to_unix(starts, :microsecond)}"
    assert has_element?(view, "input[type=checkbox][value='#{selected}']")

    assert render_submit(element(stale, "#window-selection"), %{"slots" => [selected]}) =~
             "Скачать картинку"

    assert {:ok, _} =
             Ritmica.Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"waitlist" => false},
               :any
             )

    refute has_element?(stale, "#window-selection")

    assert {:error, :forbidden} =
             Ritmica.SlotPost.create(desk.id, s.org.id, [selection(s, starts, trainer)])

    refute has_element?(stale, "#window-post-text")
    render_change(element(view, "#window-selection"), %{"slots" => [selected]})
    html = render_submit(element(view, "#window-selection"), %{"slots" => [selected]})
    assert html =~ "Скачать картинку"
    refute html =~ "Скопировать ссылку"

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "taken-window", s.customer.id, [
               selection(s, starts, trainer)
             ])

    assert render_submit(element(view, "#window-selection"), %{"slots" => [selected]}) =~
             "Окно уже занято"

    refute has_element?(view, "input[type=checkbox][value='#{selected}']")

    render_patch(view, OperationsNavigation.path(s.org.id, :windows, other_branch.id))
    refute has_element?(view, "#window-selection")
    refute has_element?(view, "#window-post-text")
    {:ok, restored, _} = live(conn, filtered)
    assert has_element?(restored, "#window-selection")
    refute has_element?(restored, "input[type=checkbox][value='#{selected}']")
  end

  test "waitlist checks a slot again before sending and tracks an accepted SMS to delivery" do
    alias Ritmica.{Bookings, Publication, Waitlist}
    alias RitmicaWeb.OperationsNavigation

    s = studio("stage-four-wait")
    trainer = performer(s)
    shift(s, trainer)
    public!(s)
    {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)

    for {key, value} <- [
          notification_adapter: WaitSMSAdapter,
          channel_providers: %{default: %{sms: %{login: "test", api_key: "test", sign: "test"}}}
        ] do
      before = Application.fetch_env(:ritmica, key)
      Application.put_env(:ritmica, key, value)

      on_exit(fn ->
        case before do
          {:ok, value} -> Application.put_env(:ritmica, key, value)
          :error -> Application.delete_env(:ritmica, key)
        end
      end)
    end

    {:ok, entry} =
      Waitlist.add(s.owner.id, s.org.id, %{
        customer_id: s.customer.id,
        branch_id: s.branch.id,
        service_id: s.service.id,
        performer_id: trainer.id,
        from_date: s.day,
        to_date: s.day
      })

    blocked = moment(s, ~T[10:00:00])
    free = moment(s, ~T[12:00:00])

    key = fn moment ->
      "#{trainer.id}:#{s.service.id}:#{DateTime.to_unix(moment, :microsecond)}"
    end

    conn = staff_conn(s.owner, "wait-owner@example.test")
    path = OperationsNavigation.path(s.org.id, :waitlist, s.branch.id, %{"entry" => entry.id})
    {:ok, view, _} = live(conn, path)

    assert has_element?(view, "#invite-sms label", trainer.name)
    refute has_element?(view, "#wait-entry-picker button", "Проверить статус SMS")
    assert has_element?(view, "#invite-sms button[disabled]")
    render_change(element(view, "#invite-sms"), %{"slot" => key.(free)})
    assert has_element?(view, "#wait-message-text", "12:00")
    assert has_element?(view, "[data-copy-field=wait-message-text]")

    assert has_element?(
             view,
             "#invite-sms button:not([disabled])",
             "Отправить приглашение по SMS"
           )

    assert render_submit(element(view, "#find-entry-slots"), %{"day" => Date.to_iso8601(s.day)}) =~
             "••••4567"

    desk = account("Waitlist desk")
    grant(s.owner, s.org, desk, :admin, [s.branch])
    {:ok, limited, _} = live(staff_conn(desk, "wait-desk@example.test"), path)

    limited_html =
      render_submit(element(limited, "#find-entry-slots"), %{"day" => Date.to_iso8601(s.day)})

    refute limited_html =~ s.customer.phone
    refute limited_html =~ "••••4567"
    refute has_element?(limited, "#invite-sms button")

    for revoke <- [:contacts, :branch] do
      recipient = account("Stale invitation")
      member = grant(s.owner, s.org, recipient, :admin, [s.branch], view_contacts: true)
      {:ok, stale, _} = live(staff_conn(recipient, "stale-#{revoke}@example.test"), path)
      render_submit(element(stale, "#find-entry-slots"), %{"day" => Date.to_iso8601(s.day)})
      assert has_element?(stale, "#invite-sms button")
      branches = if revoke == :branch, do: [add_branch(s).id], else: [s.branch.id]

      assert {:ok, _} =
               Ritmica.Identity.update_member_access(s.owner.id, s.org.id, member.id, branches, %{
                 "view_contacts" => revoke != :contacts
               })

      refute has_element?(stale, "#invite-sms button")

      assert {:error, reason} =
               Waitlist.invite_sms(recipient.id, s.org.id, entry.id, trainer.id, free)

      assert reason in [:forbidden, :not_found]
      assert all_enqueued(worker: Waitlist.SMSWorker) == []
      refute_received {:wait_sms, _}
    end

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "filled-wait-slot", s.customer.id, [
               selection(s, blocked, trainer)
             ])

    assert render_submit(element(view, "#invite-sms"), %{"slot" => key.(blocked)}) =~
             "Окно уже занято"

    assert all_enqueued(worker: Waitlist.SMSWorker) == []

    assert render_submit(element(view, "#invite-sms"), %{"slot" => key.(free)}) =~
             "SMS с приглашением ожидает отправки."

    assert render_submit(element(view, "#invite-sms"), %{"slot" => key.(free)}) =~
             "SMS с приглашением ожидает отправки."

    assert [job] = all_enqueued(worker: Waitlist.SMSWorker)
    assert {:snooze, 60} = Waitlist.SMSWorker.perform(job)
    assert_receive {:wait_sms, %{body: body}}
    assert body =~ "/form?invite="
    assert :ok = Waitlist.SMSWorker.perform(job)
    assert :ok = Waitlist.SMSWorker.perform(job)
    refute_received {:wait_sms, _}

    assert render_click(element(view, "#wait-entry-picker button", "Проверить статус SMS")) =~
             "Доставлено"

    assert {:ok, _} = Ritmica.SlotPost.create(s.owner.id, s.org.id, [selection(s, free, trainer)])
    later = moment(s, ~T[15:00:00])

    assert {:ok, pending_id} =
             Waitlist.invite_sms(s.owner.id, s.org.id, entry.id, trainer.id, later)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "filled-after-queue", s.customer.id, [
               selection(s, later, trainer)
             ])

    pending_job =
      Enum.find(all_enqueued(worker: Waitlist.SMSWorker), &(&1.args["id"] == pending_id))

    assert :ok = Waitlist.SMSWorker.perform(pending_job)
    refute_received {:wait_sms, _}

    assert {:ok, [%{id: ^pending_id, status: "unavailable"} | _]} =
             Waitlist.sms_deliveries(s.owner.id, s.org.id, s.branch.id)

    {:ok, notices, _} =
      live(conn, OperationsNavigation.path(s.org.id, :notifications, s.branch.id))

    assert has_element?(notices, "[id^=wait-delivery-]", "Доставлено")

    refute has_element?(notices, "#notify-form-reminder")

    {:ok, rules_view, _} =
      notices |> element("header a", "Настройки") |> render_click() |> follow_redirect(conn)

    refute has_element?(rules_view, "#delivery-filter")
    assert has_element?(rules_view, "#work-sidebar-nav a[aria-current=page]", "Настройки")

    render_click(element(rules_view, "#notify-edit-reminder"))
    assert assert_patch(rules_view) =~ "rule=reminder"

    render_submit(element(rules_view, "#notify-form-reminder"), %{
      "event" => "reminder",
      "hours" => "12",
      "email" => "on"
    })

    assert {:ok, rules} = Ritmica.Notifications.list_rules(s.owner.id, s.org.id)

    assert Enum.any?(
             rules,
             &(&1.event == :reminder && &1.channel == :email && &1.enabled &&
                 &1.lead_minutes == 720)
           )
  end

  test "notification rules distinguish setup states and delivery details return to filtered history" do
    alias Ritmica.{Bookings, Customers, Notifications}
    alias Ritmica.Notifications.Delivery
    alias Ritmica.Scheduling.Event
    alias RitmicaWeb.{OperationsNavigation, StudioPaths}

    s = studio("notification-rules")
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id
    trainer = performer(s)
    shift(s, trainer)

    {:ok, [booking]} =
      Bookings.book(actor, org, "notification-rules", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), trainer)
      ])

    {:ok, rule} = Notifications.configure(actor, org, :confirmed, :email, false)
    {:ok, _} = Notifications.configure(actor, org, :reminder, :email, true, 30)

    {failed, unknown} =
      for {status, reason} <- [failed: "provider_rejected", unknown: "provider_timeout"] do
        at = DateTime.utc_now()

        event =
          Repo.insert!(%Event{
            organization_id: org,
            booking_id: booking,
            kind: :confirmed,
            initiative: :staff,
            inserted_at: at
          })

        Repo.insert!(%Delivery{
          rule_id: rule.id,
          event_id: event.id,
          due_at: at,
          status: status,
          email_result: reason
        })
      end
      |> List.to_tuple()

    rules_path = StudioPaths.path(org, "notifications", branch)
    conn = staff_conn(s.owner, "notification-rules@example.test")
    {:ok, view, _} = live(conn, rules_path)
    assert has_element?(view, "#notify-confirmed", "Выключено")
    assert has_element?(view, "#notify-rescheduled", "Нет настройки")
    assert has_element?(view, "#notify-reminder", "30 мин")

    render_click(element(view, "#notify-edit-reminder"))
    assert assert_patch(view) =~ "rule=reminder"
    assert has_element?(view, "#notify-rule-dialog", "30 мин")

    render_submit(element(view, "#notify-form-reminder"), %{
      "event" => "confirmed",
      "email" => "on"
    })

    assert {:ok, rule_rows} = Notifications.list_rules(actor, org)
    assert Enum.any?(rule_rows, &(&1.id == rule.id && !&1.enabled))

    render_submit(element(view, "#notify-form-reminder"), %{
      "event" => "reminder",
      "hours" => "721",
      "email" => "on"
    })

    assert has_element?(view, "#notify-reminder-hours[aria-invalid=true]")
    refute has_element?(view, "main ritmica-toast")

    render_submit(element(view, "#notify-form-reminder"), %{"event" => "reminder"})
    assert has_element?(view, "#notify-reminder-hours[aria-invalid=true]")
    assert {:ok, unchanged} = Notifications.list_rules(actor, org)
    assert Enum.any?(unchanged, &(&1.event == :reminder && &1.lead_minutes == 30))

    render_patch(view, rules_path)
    assert_patch(view, rules_path)
    render_click(element(view, "#notify-edit-confirmed"))
    assert assert_patch(view) =~ "rule=confirmed"
    render_click(element(view, "#notify-rule-history"))
    assert assert_patch(view) =~ "event=confirmed"
    assert has_element?(view, "#delivery-#{failed.id}", "Ошибка")
    assert has_element?(view, "#delivery-#{unknown.id}", "Результат неизвестен")
    assert has_element?(view, "#delivery-return-rule")

    render_submit(element(view, "#delivery-filter"), %{
      "event" => "confirmed",
      "channel" => "email",
      "status" => "failed"
    })

    filters = assert_patch(view)
    assert filters =~ "origin_rule=confirmed"
    assert filters =~ "status=failed"
    refute has_element?(view, "#delivery-#{unknown.id}")
    render_click(element(view, "#delivery-#{failed.id} a"))
    detail = assert_patch(view)
    assert has_element?(view, "#delivery-detail", "Провайдер отклонил сообщение")
    render_click(element(view, "#delivery-source-rule"))
    assert assert_patch(view) =~ "rule=confirmed"
    assert has_element?(view, "#notify-rule-dialog", "При подтверждении записи")
    render_click(element(view, "#notify-return-delivery"))
    assert_patch(view, detail)
    render_click(element(view, "#delivery-detail a", "К доставкам"))
    assert_patch(view, filters)

    render_patch(
      view,
      OperationsNavigation.path(org, :notifications, branch, %{
        "record" => "delivery:#{unknown.id}"
      })
    )

    assert has_element?(view, "#delivery-detail", "не отправляет сообщение снова автоматически")
    assert has_element?(view, "#delivery-detail", "Провайдер не ответил вовремя")

    admin = account("Notifications without waiting list")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    assert {:ok, _} = Ritmica.Identity.delegate_notifications(actor, org, admin.id, true)

    assert {:ok, :admin} =
             Ritmica.Identity.update_role(
               s.operator.id,
               org,
               :admin,
               %{"waitlist" => false},
               :any
             )

    admin_conn = staff_conn(admin, "notification-admin@example.test")
    journal = OperationsNavigation.path(org, :notifications, branch)
    assert {:ok, restricted, html} = live(admin_conn, journal)
    assert has_element?(restricted, "#delivery-#{failed.id}")
    refute html =~ "Приглашение из очереди"
    render_submit(element(restricted, "#delivery-filter"), %{"channel" => "sms"})
    assert has_element?(restricted, ".notification-empty")
    render_patch(restricted, journal <> "&record=wait:#{unknown.id}")
    assert has_element?(restricted, "#delivery-detail", "Объект недоступен.")

    assert {:ok, consents} = Customers.list_consents(actor, org, s.customer.id)
    refute Enum.any?(consents, &(&1.purpose == "marketing"))
    assert [] == all_enqueued(worker: Notifications.Worker)
  end

  defp upload_workbook(view, data) do
    upload =
      file_input(view, "#import-workbook", :workbook, [
        %{
          name: "customers.xlsx",
          content: data,
          type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        }
      ])

    assert render_upload(upload, "customers.xlsx") =~ "customers.xlsx"
  end

  test "audit times use the branch zone and dates retain their calendar day" do
    entry = %{
      operation: "update",
      changes: %{
        "day" => %{"after" => "2035-02-13"},
        "starts_at" => %{"after" => "2035-02-13T23:10:00"},
        "cancelled_at" => %{"after" => "2035-02-13T23:15:00Z"},
        "attendance_closed_at" => %{"after" => "2035-02-14T01:20:00+02:00"}
      }
    }

    values =
      RitmicaWeb.OperationsLive.AuditCatalog.applied(entry, %{
        branch: %{time_zone: "Europe/Moscow"}
      })

    assert {"Дата", "13.02.2035"} in values
    assert {"Начало", "14.02.2035 02:10"} in values
    assert {"Отмена занятия", "14.02.2035 02:15"} in values
    assert {"Посещение закрыто", "14.02.2035 02:20"} in values
  end

  test "audit selectors open named branch history and show saved changes" do
    s = studio("named-audit")

    {:ok, _} =
      Ritmica.Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{name: "Восток"})

    conn = staff_conn(s.owner, "named-audit@example.test")

    {:ok, view, _} =
      live(
        conn,
        RitmicaWeb.OperationsNavigation.path(s.org.id, :audit, s.branch.id, %{"all_dates" => "1"})
      )

    for id <- ~w(audit-actor audit-action audit-type audit-sort filter-branch) do
      assert has_element?(view, "#audit-filter ##{id} [role=combobox]")
    end

    refute has_element?(view, "#audit-filter input[type=number]")

    assert Enum.map(
             LazyHTML.query(LazyHTML.from_fragment(render(view)), "#audit-action [role=option]"),
             fn option -> option |> LazyHTML.text() |> String.trim() end
           ) == ["Все действия", "Создал", "Изменил", "Удалил"]

    render_change(element(view, "#audit-filter"), %{
      "_target" => ["subject_type"],
      "subject_type" => "branch",
      "from" => "",
      "to" => ""
    })

    assert_patch(view)
    assert has_element?(view, "#audit-subject [role=option]", "Восток")

    render_submit(element(view, "#audit-filter"), %{
      "actor" => to_string(s.owner.id),
      "action" => "update",
      "subject_type" => "branch",
      "subject" => to_string(s.branch.id),
      "sort" => "oldest",
      "from" => "",
      "to" => ""
    })

    assert_patch(view)
    assert has_element?(view, ".audit-list a", "Восток")
    render_click(element(view, ".audit-list a"))
    assert_patch(view)
    refute has_element?(view, "#audit-detail", "Было")
    assert has_element?(view, "#audit-detail", "Изменил")
    assert has_element?(view, "#audit-detail .audit-changes", "Восток")
    render_click(element(view, "#audit-detail a", "История объекта"))
    assert assert_patch(view) =~ "subject_type=branch"
    assert has_element?(view, "#audit-subject input[checked][value='#{s.branch.id}']")
  end
end

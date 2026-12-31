defmodule Ritmica.GrowthWorkplaceTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "marketing channel settings separate permission, readiness and latest recipient statuses" do
    alias Ritmica.{CRM, Campaigns, Notifications, Organizations}
    alias Ritmica.Campaigns.{Campaign, Recipient}
    alias RitmicaWeb.StudioPaths

    s = studio("campaign-channel-status")
    other = studio("foreign-campaign-channel-status")
    org = s.org.id
    actor = s.owner.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:crm])
    {:ok, _} = Organizations.set_blocks(other.operator.id, other.org.id, [:crm])
    {:ok, segment} = CRM.save_segment(actor, org, "Proof audience", %{"stage" => "new"})
    {:ok, _} = Notifications.configure(actor, org, :campaign, :sms, true)

    older =
      Repo.insert!(%Campaign{
        organization_id: org,
        request_key: "previous",
        segment_id: segment.id,
        actor_id: actor,
        channel: :sms,
        body: "Synthetic previous campaign"
      })

    recent =
      Repo.insert!(%Campaign{
        organization_id: org,
        request_key: "current",
        segment_id: segment.id,
        actor_id: actor,
        channel: :sms,
        body: "Synthetic recent campaign"
      })

    for {campaign, status} <- [{older, :delivered}, {recent, :failed}] do
      Repo.insert!(%Recipient{
        organization_id: org,
        campaign_id: campaign.id,
        customer_id: s.customer.id,
        status: status
      })
    end

    assert {:ok, %{sms: %{id: id, counts: %{failed: 1}}, push: nil}} =
             Campaigns.latest_by_channel(actor, org)

    assert id == recent.id
    assert {:error, :forbidden} = Campaigns.latest_by_channel(other.owner.id, org)

    assert {:ok, %{sms: nil, push: nil}} =
             Campaigns.latest_by_channel(other.owner.id, other.org.id)

    conn = staff_conn(s.owner, "campaign-channel-status@example.test")
    path = StudioPaths.path(org, "campaigns", s.branch.id)
    assert {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#campaign-channel-sms [role=switch][aria-checked=true]")
    assert has_element?(view, "#campaign-channel-sms", "Канал недоступен")
    assert has_element?(view, "#campaign-channel-sms", "Ошибка · 1")
    refute has_element?(view, "#campaign-channel-sms", "Доставлено")
    assert has_element?(view, "#campaign-channel-push", "Истории пока нет")
    assert [] == all_enqueued(worker: Campaigns.Worker)
  end

  test "discount picker bounds 10000 customers, keeps selection and rechecks the branch" do
    alias RitmicaWeb.GrowthLive.SectionData
    s = studio("paged-discount")
    a = s.owner.id
    o = s.org.id
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, o, [:crm])

    Repo.query!(
      "INSERT INTO customers (organization_id,branch_id,name,inserted_at,updated_at) SELECT $1,$2,'Клиент',now(),now() FROM generate_series(1,9999)",
      [o, s.branch.id]
    )

    Repo.query!("ANALYZE customers")

    params = %{"org" => to_string(o), "branch" => to_string(s.branch.id), "section" => "loyalty"}
    load = fn params -> SectionData.load(%{actor: a, params: params, live_action: :crm}) end
    {{:ok, closed}, _, qs} = Ritmica.QueryProbe.capture(fn -> load.(params) end, self())
    assert closed.rows == []
    refute Enum.any?(qs, &(Ritmica.QueryProbe.source(&1) == "customers"))

    {{:ok, first}, _, qs} =
      Ritmica.QueryProbe.capture(fn -> load.(Map.put(params, "new", "1")) end, self())

    assert length(first.rows) == Ritmica.ListPage.size()
    assert Enum.any?(qs, &(&1.rows == 31 and String.contains?(&1.sql, "customers")))
    refute Enum.any?(qs, &(&1.rows > 31 or String.contains?(&1.sql, "gallery")))

    assert {:ok, second} =
             SectionData.discount_page(a, o, s.branch, "", [first.customer_next, 0], nil)

    assert MapSet.disjoint?(MapSet.new(first.rows), MapSet.new(second.rows))

    assert {:ok, %{rows: [selected]}} =
             SectionData.discount_page(a, o, s.branch, "Нет совпадения", [0], s.customer.id)

    assert selected.id == s.customer.id
    other = add_branch(s)
    assert {:error, :forbidden} = SectionData.discount_page(a, o, other, "", [0], s.customer.id)
    conn = staff_conn(s.owner, "picker@example.test")

    {:ok, view, _} =
      live(conn, RitmicaWeb.GrowthNavigation.path(o, :loyalty, s.branch.id, %{"new" => "1"}))

    view |> form("#growth-discount", %{"customer" => to_string(s.customer.id)}) |> render_change()
    assert render_click(element(view, "#discount-next")) =~ "Страница 2"
    assert render_click(element(view, "#discount-back")) =~ "Страница 1"

    render_change(element(view, "#growth-discount"), %{
      "customer_search" => "Missing",
      "customer" => to_string(s.customer.id)
    })

    refute has_element?(view, "#discount-next")
    assert has_element?(view, "#growth-discount", "Client")
  end

  test "literal search and telephone policies keep their independent matching rules" do
    s = studio("literal-search")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, o, [:crm])
    {:ok, other} = Ritmica.Customers.create(a, o, b, %{name: "Йога %_\\", phone: "+442079460123"})

    for text <- ["й", "Йо", "%", "_", "\\"] do
      assert {:ok, %{rows: [row]}} = Ritmica.CRM.search_page(a, o, %{"name" => text}, 0, :name)
      assert row.id == other.id
    end

    assert {:ok, %{rows: []}} = Ritmica.CRM.search_page(a, o, %{"name" => "йога"}, 0, :name)

    for value <- ["8 (999) 123-45-67", "+79991234567", "8999"] do
      assert {:ok, %{rows: [client]}} =
               Ritmica.Customers.search(a, o, b, Ritmica.Customers.phone_criterion(value))

      assert client.id == s.customer.id
    end

    assert {:ok, %{rows: []}} = Ritmica.Customers.search(a, o, b, {:phone_prefix, "12345"})
    assert ["%12345%"] = Ritmica.Phone.search_patterns("12345")
    assert {:ok, %{rows: [uk]}} = Ritmica.Customers.search(a, o, b, {:phone, "+44 20 7946 0123"})
    assert uk.id == other.id
  end

  defmodule GrowthDeliveryAdapter do
    def send(:sms, _), do: {:delivered, "workplace-test"}
  end

  test "automation preview is inert, rule requires explicit activation, conditions and access are current" do
    alias Ritmica.{Campaigns, CRM, Customers, Organizations, Notifications}
    alias RitmicaWeb.GrowthNavigation
    previous = Application.get_env(:ritmica, :notification_adapter)
    Application.put_env(:ritmica, :notification_adapter, GrowthDeliveryAdapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :notification_adapter, previous),
        else: Application.delete_env(:ritmica, :notification_adapter)
    end)

    s = studio("launch-rule")
    a = s.owner.id
    o = s.org.id
    c = s.customer.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])
    {:ok, _} = Notifications.configure(a, o, :campaign, :sms, true)

    {:ok, _} =
      Customers.record_consent(a, o, c, %{
        purpose: "marketing",
        policy_version: "1",
        granted: true
      })

    {:ok, _} =
      Customers.update(a, o, c, %{birth_date: Date.shift(Campaigns.Scenarios.today(), year: -20)})

    {:ok, seg} = CRM.save_segment(a, o, "Новые", %{"lifecycle" => "new"})
    conn = staff_conn(s.owner, "launch-rule@example.test")
    {:ok, v, _} = live(conn, GrowthNavigation.path(o, :campaigns, s.branch.id, %{"new" => "1"}))

    fields = %{
      "segment" => to_string(seg.id),
      "scenario" => "birthday",
      "channel" => "sms",
      "body" => "Тест"
    }

    render_submit(form(v, "#growth-campaign", fields))
    assert has_element?(v, "#campaign-audience", s.customer.name)
    refute has_element?(v, "#growth-launch")
    assert {:ok, []} = Campaigns.rules(a, o)
    render_click(element(v, "[phx-click=save-rule]"))
    assert {:ok, [%{active: false} = rule]} = Campaigns.rules(a, o)
    assert has_element?(v, "#rule-#{rule.id}", "Выключен")
    assert {:ok, []} = Campaigns.list(a, o)
    render_click(element(v, "[phx-click=toggle-rule]"))
    assert has_element?(v, "#rule-#{rule.id}", "Включён")
    args = %{org: o, actor: a, date: Date.to_iso8601(Campaigns.Scenarios.today())}
    assert :ok = perform_job(Campaigns.Daily, args)
    assert :ok = perform_job(Campaigns.Daily, args)
    assert {:ok, [run]} = Campaigns.list(a, o)
    row = Repo.get_by!(Campaigns.Recipient, campaign_id: run.id)
    assert :ok = Campaigns.process(o, row.id)
    assert Repo.reload!(row).status == :delivered
    assert :ok = Campaigns.process(o, row.id)
    render_click(element(v, "[phx-click=toggle-rule]"))
    assert has_element?(v, "#rule-#{rule.id}", "Выключен")

    assert {:ok, view, _} =
             live(
               conn,
               GrowthNavigation.path(o, :campaigns, s.branch.id, %{"campaign" => run.id})
             )

    assert has_element?(view, "#growth-campaign-result", "Из них вернулись")
  end

  test "campaign creation returns from segment and channel without launching or leaking drafts" do
    alias Ritmica.{Campaigns, CRM, Organizations}
    alias RitmicaWeb.GrowthNavigation
    s = studio("composer")
    o = s.org.id
    a = s.owner.id
    b = s.branch.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])
    conn = staff_conn(s.owner, "composer@example.test")
    {:ok, view, _} = live(conn, GrowthNavigation.path(o, :campaigns, b))
    view |> element("#growth-open") |> render_click()
    assert_patch(view)
    view |> element("#growth-sheet [phx-click=segment]") |> render_click()
    assert_patch(view)

    view
    |> form("#growth-segment", %{"segment_name" => "Тест", "visit_state" => "never"})
    |> render_submit()

    assert {:ok, [segment]} = CRM.segments(a, o)
    assert assert_patch(view) =~ "segment=#{segment.id}"
    assert has_element?(view, "#growth-campaign", "Тест")
    fields = %{"segment" => to_string(segment.id), "body" => "PrivateDraft", "channel" => "sms"}
    assert render_submit(form(view, "#growth-campaign", fields)) =~ "Все получатели исключены"
    refute has_element?(view, "#growth-launch")
    view |> element("#growth-preview [phx-click=settings]") |> render_click()
    refute assert_patch(view) =~ "PrivateDraft"
    view |> element("#campaign-channel-sms [role=switch]") |> render_click()
    view |> element("a", "Вернуться к кампании") |> render_click()
    refute assert_patch(view) =~ "PrivateDraft"
    assert has_element?(view, "#growth-campaign textarea", "PrivateDraft")
    refute has_element?(view, "#growth-preview")
    view |> form("#growth-campaign", fields) |> render_submit()
    view |> element("#growth-preview [phx-click=segment]") |> render_click()
    assert_patch(view)
    assert has_element?(view, "#growth-segment")

    view
    |> form("#growth-segment", %{"segment_name" => "Тест", "name" => "NobodyHere"})
    |> render_submit()

    assert_patch(view)
    assert render_submit(form(view, "#growth-campaign", fields)) =~ "В сегменте нет клиентов"
    refute has_element?(view, "#growth-launch")
    render_click(view, "close-campaign")
    view |> element("[phx-click=discard]") |> render_click()
    assert_patch(view)
    refute has_element?(view, "#growth-sheet")
    assert {:ok, []} = Campaigns.list(a, o)

    source =
      GrowthNavigation.path(o, :segments, b, %{
        "segment" => segment.id,
        "current" => "1",
        "name" => "Test"
      })

    {:ok, card, _} = live(conn, source)
    card |> element("#segment-campaign") |> render_click()
    assert_patch(card)
    render_click(card, "close-campaign")
    assert_patch(card, source)
    assert has_element?(card, "#segment-preview-result")
    refute has_element?(card, "#growth-campaign")

    card |> element("a", "Создать кампанию") |> render_click()
    assert has_element?(card, "#growth-campaign", "Тест")
    refute render(card) =~ "PrivateDraft"
    url = assert_patch(card)
    card |> form("#growth-campaign", fields) |> render_change()
    other = add_branch(s)
    render_patch(card, String.replace(url, "branch=#{b}", "branch=#{other.id}"))
    refute render(card) =~ "PrivateDraft"
    admin = account("Restricted")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    {:ok, _, denied} = live(staff_conn(admin, "restricted@example.test"), url)
    assert denied =~ "Раздел недоступен"
    refute denied =~ "growth-campaign"
    assert {:error, :forbidden} = Campaigns.preview(admin.id, o, segment.id, :sms, "Test")
  end

  test "campaign preview accepts 1000, rejects 1001 and always rechecks after editing" do
    alias Ritmica.{Campaigns, CRM, Customers, Notifications, Organizations}
    s = studio("campaign-limit")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    previous = Application.get_env(:ritmica, :notification_adapter)
    Application.put_env(:ritmica, :notification_adapter, GrowthDeliveryAdapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :notification_adapter, previous),
        else: Application.delete_env(:ritmica, :notification_adapter)
    end)

    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])
    {:ok, _} = Notifications.configure(a, o, :campaign, :sms, true)

    {:ok, _} =
      Customers.record_consent(a, o, s.customer.id, %{
        purpose: "marketing",
        policy_version: "1",
        granted: true
      })

    {:ok, seg} = CRM.save_segment(a, o, "Все", %{"visit_state" => "never"})
    now = DateTime.utc_now()

    rows =
      for i <- 2..1000,
          do: %{
            organization_id: o,
            branch_id: b,
            name: "Member #{i}",
            inserted_at: now,
            updated_at: now
          }

    {999, _} = Repo.insert_all(Customers.Customer, rows)
    Repo.query!("ANALYZE customers")
    conn = staff_conn(s.owner, "limit@example.test")

    {:ok, view, _} =
      live(conn, RitmicaWeb.GrowthNavigation.path(o, :campaigns, b, %{"new" => "1"}))

    fields = %{
      "segment" => to_string(seg.id),
      "channel" => "sms",
      "body" => String.duplicate("Я", 500)
    }

    view |> form("#growth-campaign", fields) |> render_submit()
    assert has_element?(view, "#growth-preview", "1000")
    assert has_element?(view, "#growth-launch", "Запустить для 1")
    view |> element("[phx-click=edit-campaign]") |> render_click()
    view |> form("#growth-campaign", %{fields | "body" => "Изменено"}) |> render_change()
    refute has_element?(view, "#growth-launch")
    {:ok, _} = Customers.create(a, o, b, %{name: "Overflow"})
    view |> form("#growth-campaign", fields) |> render_submit()
    assert has_element?(view, "#growth-preview", "больше 1000")
    refute has_element?(view, "#growth-launch")
    assert {:ok, []} = Campaigns.list(a, o)
  end

  test "category lookup shows classifications and member search stays within the selected category" do
    alias Ritmica.{CRM, Customers, Organizations}
    s = studio("category-lookup")
    a = s.owner.id
    o = s.org.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])
    {:ok, group} = CRM.save_category(a, o, "Утро")
    {:ok, one} = Customers.create(a, o, s.branch.id, %{name: "Анна Первая"})
    {:ok, two} = Customers.create(a, o, s.branch.id, %{name: "Анна Вторая"})
    {:ok, _} = CRM.assign_category(a, o, one.id, nil, group.id)
    {:ok, _} = CRM.assign_category(a, o, s.customer.id, nil, group.id)
    assert {:error, _} = CRM.category_search(-1, o, "Анна", 1)
    assert {:error, _} = CRM.category_name(-1, o, group.id)
    conn = staff_conn(s.owner, "category-lookup@example.test")
    {:ok, v, _} = live(conn, RitmicaWeb.GrowthNavigation.path(o, :categories, s.branch.id))
    render_change(form(v, "#category-lookup", %{"lookup" => " анна "}))
    assert has_element?(v, "#category-result-#{one.id}", "Утро")
    assert has_element?(v, "#category-result-#{two.id}", "Без категории")
    refute has_element?(v, "#category-result-#{s.customer.id}")
    render_click(element(v, "#client-name-#{two.id}"))
    assert has_element?(v, "#customer-category-name", "Без категории")
    render_click(element(v, "#customer-card a", "К результатам поиска"))
    render_click(element(v, "#client-name-#{one.id}"))
    assert has_element?(v, "#customer-category-name", "Утро")
    render_click(element(v, "#customer-card a", "К результатам поиска"))
    assert has_element?(v, "#category-lookup-input[value=анна]")
    render_click(element(v, "#category-hit-#{one.id}"))
    assert has_element?(v, "#member-open-#{s.customer.id}")
    render_change(form(v, "#find-member", %{"name" => "Анна"}))
    assert has_element?(v, "#member-open-#{one.id}")
    refute has_element?(v, "#member-open-#{two.id}")
    refute has_element?(v, "#member-open-#{s.customer.id}")
    assert has_element?(v, "#crm-card [phx-click=membership]", "Убрать из категории")
    render_click(element(v, "#member-open-#{one.id}"))
    render_click(element(v, "#customer-card a", "К категории"))
    assert has_element?(v, "#category-member-name[value=Анна]")
    render_change(form(v, "#find-member", %{"name" => "Вторая"}))
    assert has_element?(v, "#crm-card .work-empty", "Клиенты не найдены.")
    render_click(element(v, "#crm-card [data-group-close]"))
    assert has_element?(v, "#category-result-#{two.id}")
    render_click(element(v, "#category-lookup a", "Сбросить"))
    assert has_element?(v, "#crm-directory", "Утро")
  end

  test "category membership is shared with the client card, preserves stage and checks stale transfers" do
    alias Ritmica.{CRM, Customers, Organizations}
    s = studio("membership")
    a = s.owner.id
    o = s.org.id
    c = s.customer.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])
    {:ok, old} = CRM.save_category(a, o, "Первая")
    Repo.update!(Ecto.Changeset.change(s.customer, stage: "retained", category_id: old.id))
    conn = staff_conn(s.owner, "members@example.test")
    {:ok, v, _} = live(conn, RitmicaWeb.GrowthNavigation.path(o, :categories, s.branch.id))
    assert has_element?(v, "header h1", "Категории клиентов")
    assert has_element?(v, "#work-sidebar-nav a", "Категории клиентов")
    render_click(element(v, "#growth-open"))

    render_submit(
      form(v, "#growth-category", %{"name" => "Вторая", "description" => "Мои клиенты"})
    )

    assert has_element?(v, "p", "Мои клиенты")
    render_click(element(v, "#edit-category"))
    render_submit(form(v, "#growth-category", %{"name" => "Вторая", "description" => "Правка"}))
    assert has_element?(v, "dialog#crm-card .crm-description", "Правка")
    assert has_element?(v, "#crm-directory tbody", "Правка")
    render_click(element(v, "#crm-card [data-group-close]"))
    refute has_element?(v, "#crm-card")
    render_click(element(v, "#crm-directory .table-entity-link", "Вторая"))
    render_click(element(v, "a", "Добавить клиента"))
    render_change(form(v, "#find-member", %{"name" => s.customer.name}))
    assert has_element?(v, "[phx-click=membership][data-confirm]")
    render_click(element(v, "[phx-click=membership]"))
    assert {:ok, %{stage: "retained", category_id: id}} = Customers.get(a, o, c)
    assert is_integer(id) and id != old.id
    assert {:error, :category_changed} = CRM.assign_category(a, o, c, old.id, nil)
    render_click(element(v, "#crm-card a", s.customer.name))
    assert has_element?(v, "#crm-card")
    refute has_element?(v, "#customer-search")
    assert has_element?(v, "#customer-card a", "К категории")
    render_click(element(v, "#customer-card a", "К категории"))
    refute has_element?(v, "#customer-card")
    assert has_element?(v, "#crm-card a", s.customer.name)
    render_click(element(v, "[phx-click=delete-category]"))
    assert {:ok, %{stage: "retained", category_id: nil}} = Customers.get(a, o, c)
  end

  test "templates are off until enabled, snapshot refreshes manually and nightly" do
    alias Ritmica.{CRM, Customers, Organizations}
    s = studio("segment-snapshot")
    a = s.owner.id
    o = s.org.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])
    conn = staff_conn(s.owner, "segments@example.test")
    {:ok, v, _} = live(conn, RitmicaWeb.GrowthNavigation.path(o, :segments, s.branch.id))
    refute has_element?(v, "a", s.customer.name)
    assert has_element?(v, "#segment-examples h3", "Ещё не посещали")
    render_click(element(v, "#crm-open-never"))
    assert has_element?(v, "dialog#crm-card", "У клиента пока нет засчитанных визитов.")
    assert {:ok, []} = CRM.segments(a, o)
    render_click(element(v, "#crm-card [phx-click=enable]"))
    assert has_element?(v, "a", s.customer.name)
    {:ok, [seg]} = CRM.segments(a, o)
    {:ok, _} = Customers.create(a, o, s.branch.id, %{name: "Второй", phone: "+79991234561"})
    assert {:ok, [_]} = CRM.segment_members(a, o, seg.id)
    render_click(element(v, "[phx-click=refresh]"))
    assert has_element?(v, "a", "Второй")
    render_change(form(v, "#growth-audience", %{"name" => "Второй"}))
    assert has_element?(v, "a", "Второй")
    refute has_element?(v, "a", s.customer.name)
    assert has_element?(v, "strong", "Клиентов в сегменте · 2")
    render_click(element(v, "#edit-segment"))

    render_submit(
      form(v, "#growth-segment", %{
        "segment_name" => "Без визитов",
        "description" => "Пока без посещений",
        "visit_state" => "never"
      })
    )

    assert has_element?(v, "#crm-card h2", "Без визитов")
    assert has_element?(v, "#crm-directory", "Пока без посещений")
    render_click(element(v, "#crm-card [data-group-close]"))
    render_click(element(v, "#crm-edit-#{seg.id}"))
    assert has_element?(v, "#segment-editor textarea", "Пока без посещений")
    render_click(element(v, "#segment-editor [data-group-close]"))
    refute has_element?(v, "#crm-card")
    render_click(element(v, "#crm-open-#{seg.id}"))
    assert has_element?(v, "#crm-card .crm-description", "Пока без посещений")
    {:ok, _} = Customers.create(a, o, s.branch.id, %{name: "Третий", phone: "+79991234562"})
    assert :ok = perform_job(CRM.Nightly, %{})
    assert :ok = perform_job(CRM.Nightly, %{actor: a, org: o})
    assert_enqueued(worker: CRM.Nightly, args: %{actor: a, org: o, segment: seg.id})
    assert :ok = perform_job(CRM.Nightly, %{actor: a, org: o, segment: seg.id})
    assert {:ok, [_, _, _]} = CRM.segment_members(a, o, seg.id)
    render_click(element(v, "[phx-click=disable]"))
    assert :ok = perform_job(CRM.Nightly, %{actor: a, org: o, segment: seg.id})
    assert {:ok, []} = CRM.segment_members(a, o, seg.id)
    assert {:ok, []} = CRM.search(a, o, %{"inactive_days" => 30, "visit_state" => "no_upcoming"})
  end

  test "live membership, saved membership and name matches stay distinct after reassignment" do
    alias Ritmica.{CRM, Customers, Organizations}
    s = studio("membership-check")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])
    {:ok, category} = CRM.save_category(a, o, "Утро")
    {:ok, _} = CRM.assign_category(a, o, s.customer.id, nil, category.id)

    {:ok, segment} =
      CRM.create_segment(
        a,
        o,
        "Утро без визитов",
        "",
        %{"category_id" => category.id, "visit_state" => "never"},
        true
      )

    {:ok, _} = CRM.assign_category(a, o, s.customer.id, category.id, nil)

    for i <- 1..7 do
      {:ok, person} =
        Customers.create(a, o, b, %{name: "Участник #{i}", phone: "+7999567890#{i}"})

      {:ok, _} = CRM.assign_category(a, o, person.id, nil, category.id)
    end

    conn = staff_conn(s.owner, "membership@example.test")
    {:ok, view, _} = live(conn, RitmicaWeb.GrowthNavigation.path(o, :segments, b))
    assert has_element?(view, "#segment-count-#{segment.id}", "1")
    render_click(element(view, "#crm-open-#{segment.id}"))
    assert has_element?(view, "#segment-client-#{s.customer.id}", "Без категории")
    render_click(element(view, "#preview-saved-segment"))
    assert has_element?(view, "#segment-preview-result", "Подходят по условиям · 7")
    assert has_element?(view, "#crm-card tbody", "Участник 7")
    refute has_element?(view, "#segment-client-#{s.customer.id}")
    render_change(form(view, "#growth-audience", %{"name" => "Участник 6"}))
    assert has_element?(view, "#segment-preview-result", "Найдено по имени · 1")
    refute has_element?(view, "#crm-card tbody", "Участник 7")
    render_click(element(view, "#segment-snapshot"))
    assert has_element?(view, "#segment-snapshot-result", "Найдено по имени · 0")
    render_click(element(view, "#crm-card .work-empty a"))
    assert has_element?(view, "#segment-client-#{s.customer.id}")
    assert {:ok, [_]} = CRM.segment_members(a, o, segment.id)
    render_click(element(view, "#crm-card [phx-click=refresh]"))
    assert has_element?(view, "#segment-count-#{segment.id}", "7")

    {:ok, _} = CRM.delete_category(a, o, category.id)
    render_click(element(view, "#edit-segment"))

    assert has_element?(
             view,
             "#segment-classification [role=combobox] [data-content='Категория недоступна']"
           )

    render_click(element(view, "#preview-segment"))
    assert has_element?(view, "#segment-classification", "Выберите доступную категорию")
  end

  test "segment examples can be edited, previewed, saved and checked independently of refresh" do
    alias Ritmica.{CRM, Organizations}
    alias RitmicaWeb.GrowthNavigation
    s = studio("segment-preview")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, o, [:crm, :payments, :passes_and_gift_cards])

    conn = staff_conn(s.owner, "preview-segment@example.test")
    {:ok, view, _} = live(conn, GrowthNavigation.path(o, :segments, b))

    assert has_element?(view, "#segment-examples h2", "Начать с примера")
    assert has_element?(view, "#segment-examples #crm-edit-ended")
    render_click(element(view, "#crm-edit-inactive"))
    assert has_element?(view, "#segment-editor input[name=inactive_days][value='30']")
    assert has_element?(view, "#segment-result", "Нет будущей записи")
    render_click(element(view, "#preview-segment"))
    assert has_element?(view, "#segment-preview-result strong", "Подходят по условиям · 0")

    draft = %{
      "segment_name" => "Тест предпросмотра",
      "name" => s.customer.name,
      "inactive_days" => "",
      "visit_state" => "no_upcoming"
    }

    render_change(form(view, "#growth-segment", draft))
    render_click(element(view, "#preview-segment"))
    assert has_element?(view, "#segment-preview-result strong", "Подходят по условиям · 1")
    assert has_element?(view, "#segment-preview-result li", s.customer.name)
    assert {:ok, []} = CRM.segments(a, o)

    changed = Map.put(draft, "name", "Такого клиента нет")
    render_change(form(view, "#growth-segment", changed))
    assert has_element?(view, "#segment-preview-result", "Условия изменились.")
    refute has_element?(view, "#segment-preview-result li")
    render_click(element(view, "#preview-segment"))
    assert has_element?(view, "#segment-preview-result", "Подходят по условиям · 0")

    render_change(form(view, "#growth-segment", draft))
    render_click(element(view, "#preview-segment"))
    render_submit(form(view, "#growth-segment", draft))
    assert {:ok, [%{enabled: false, calculated_at: nil} = segment]} = CRM.segments(a, o)

    render_click(element(view, "#preview-saved-segment"))
    assert has_element?(view, "#segment-preview-result", "Подходят по условиям · 1")
    assert {:ok, [^segment]} = CRM.segments(a, o)
    assert {:ok, []} = CRM.segment_members(a, o, segment.id)
  end

  test "a role without finance cannot see purchase examples or preview a saved financial segment" do
    alias Ritmica.{CRM, Identity, Organizations}
    alias RitmicaWeb.GrowthNavigation
    s = studio("segment-preview-scope")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, o, [:crm, :payments, :passes_and_gift_cards])

    desk = account("Segment reader")
    grant(s.owner, s.org, desk, :admin, [s.branch])

    assert {:ok, :admin} =
             Identity.update_role(
               s.operator.id,
               o,
               :admin,
               %{"crm" => true, "finance" => false},
               :any
             )

    criteria = %{"turnover" => %{"currency" => "RUB", "min_minor" => 0, "max_minor" => 100}}

    {:ok, restricted} =
      CRM.create_segment(a, o, "Скрытый критерий", "Оборот до 1 RUB", criteria, false)

    assert {:error, :forbidden} = CRM.preview_segment(desk.id, o, criteria)
    assert {:error, :forbidden} = CRM.preview_segment(desk.id, o, {:saved, restricted.id})

    {:ok, regular} =
      CRM.create_segment(a, o, "Доступное условие", "", %{"visit_state" => "never"}, false)

    conn = staff_conn(desk, "segment-reader@example.test")
    {:ok, view, html} = live(conn, GrowthNavigation.path(o, :segments, b))
    refute html =~ "Скрытый критерий"
    refute has_element?(view, "#crm-edit-ended")
    render_click(element(view, "#crm-open-#{regular.id}"))
    render_click(element(view, "#preview-saved-segment"))
    assert has_element?(view, "#segment-preview-result", "Подходят по условиям · 1")

    {:ok, _, denied} =
      live(conn, GrowthNavigation.path(o, :segments, b, %{"segment" => restricted.id}))

    refute denied =~ "Скрытый критерий"
    refute denied =~ "Оборот до 1 RUB"
    refute denied =~ "Проверить состав"
  end

  test "funnel counts distinct customers and automatic visits, independently of manual stages" do
    alias Ritmica.{Bookings, CRM, Organizations, Repo}
    s = studio("automatic-funnel")
    org = s.org.id
    actor = s.owner.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:crm])
    Repo.update!(Ecto.Changeset.change(s.customer, stage: "lost"))
    trainer = performer(s)
    shift(s, trainer)

    load = fn stage ->
      {:ok, result} =
        CRM.Funnel.load(actor, org, s.branch.id, %{name: nil, stage: stage, page: 1, order: :id})

      result
    end

    assert load.("unbooked").total == 1

    [first, second] =
      for {time, key} <- [{~T[10:00:00], "first"}, {~T[14:00:00], "second"}] do
        {:ok, [booking]} =
          Bookings.book(actor, org, "funnel-" <> key, s.customer.id, [
            selection(s, moment(s, time), trainer)
          ])

        Repo.get!(Ritmica.Scheduling.Booking, booking)
      end

    assert load.("waiting").total == 1
    now = DateTime.utc_now()

    Repo.update!(
      Ecto.Changeset.change(first,
        starts_at: DateTime.add(now, -50, :hour),
        ends_at: DateTime.add(now, -49, :hour)
      )
    )

    assert load.("once").total == 1
    assert load.("repeat").rows == []

    Repo.update!(
      Ecto.Changeset.change(second,
        starts_at: DateTime.add(now, -26, :hour),
        ends_at: DateTime.add(now, -25, :hour)
      )
    )

    result = load.("repeat")
    assert [%{bookings: 2, visits: 2}] = result.rows

    assert %{"all" => 1, "booked" => 1, "visited" => 1, "repeat" => 1, "once" => 0} =
             result.totals

    assert {:ok, [_]} = CRM.search(actor, org, %{"visit_state" => "repeat"})

    assert {:ok, [_]} =
             Bookings.no_show(actor, org, "late-no-show", second.id, "Уточнили через день")

    assert load.("repeat").total == 0
    assert load.("once").total == 1
    assert {:ok, []} = CRM.search(actor, org, %{"visit_state" => "repeat"})
    assert {:ok, [_]} = CRM.search(actor, org, %{"visit_state" => "once"})
  end

  test "resetting an empty funnel search retains the stage, order and branch" do
    s = studio("funnel-empty")
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:crm])
    conn = staff_conn(s.owner, "funnel-empty@example.test")
    context = %{"stage" => "unbooked", "sort" => "name"}
    path = &RitmicaWeb.GrowthNavigation.path(s.org.id, :funnel, s.branch.id, &1)
    {:ok, view, _} = live(conn, path.(Map.put(context, "name", "ZZZZZZZ")))

    render_click(element(view, ".customer-funnel .work-empty a", "Сбросить"))
    assert_patch(view, path.(context))
    assert has_element?(view, ".customer-funnel tbody", s.customer.name)
    refute has_element?(view, ".customer-funnel .work-empty a")
  end

  test "CRM list and customer visits retain independent signed pages" do
    alias RitmicaWeb.{GrowthNavigation, PageTrail}
    alias RitmicaWeb.GrowthLive.CustomerOverlay
    data = %{org: %{id: 17}, branch: %{id: 5}, section: :segments}
    context = %{actor: 7}
    query = %{"after" => "37", "segment" => "2", "sort" => "name"}

    list =
      GrowthNavigation.path(17, :segments, 5, query)
      |> PageTrail.link(context, %{1 => %{}, 2 => %{"after" => "37"}}, 2)

    decode = fn url ->
      URI.decode_query(URI.parse(url).query)
      |> Map.merge(%{"org" => "17", "section" => "segments"})
    end

    source = decode.(list)

    card =
      CustomerOverlay.url(data, source, %{"client" => 9, "client_branch" => 8, "before" => 21})
      |> PageTrail.link(context, %{1 => %{}, 2 => %{"before" => "21"}}, 2)

    assert {^source, %{current: %{"after" => "37"}}, %{"client_branch" => "8"},
            %{current: %{"before" => "21"}}} =
             CustomerOverlay.split(decode.(card), card, 7)

    assert CustomerOverlay.url(data, source, %{}) == list
  end

  test "editing from the funnel updates the same screen and preserves the filtered list" do
    alias RitmicaWeb.GrowthNavigation
    s = studio("funnel-overlay")
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:crm])
    conn = staff_conn(s.owner, "overlay@example.test")

    url =
      GrowthNavigation.path(s.org.id, :funnel, s.branch.id, %{
        "sort" => "name",
        "stage" => "unbooked",
        "name" => "Client"
      })

    {:ok, view, _} = live(conn, url)
    render_click(element(view, "#client-open-#{s.customer.id}"))
    assert has_element?(view, "h1", "Воронка")
    render_click(element(view, "#customer-edit"))
    assert has_element?(view, ".customer-funnel")
    render_submit(element(view, "#customer-editor"), %{"name" => "Client Updated"})
    assert has_element?(view, "#customer-card h2", "Client Updated")
    render_click(element(view, "#customer-card [aria-label=Закрыть]"))
    assert_patch(view, url)
    assert has_element?(view, ".customer-funnel tbody", "Client Updated")
    refute has_element?(view, "#customer-card")
  end

  test "client card and visit preserve the saved segment cursor and funnel stage" do
    alias Ritmica.{Bookings, CRM, Customers, Organizations}
    alias RitmicaWeb.{GrowthNavigation, OperationsNavigation}

    s = studio("growth-client-return")
    org = s.org.id
    branch = s.branch.id
    actor = s.owner.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:crm])

    {:ok, target} =
      Customers.create(actor, org, branch, %{name: "Вероника", phone: "+79991234001"})

    Repo.update!(Ecto.Changeset.change(target, stage: "retained"))
    {:ok, segment} = CRM.save_segment(actor, org, "Удержанные", %{"stage" => "retained"})
    trainer = performer(s)
    shift(s, trainer)

    {:ok, [_]} =
      Bookings.book(actor, org, "growth-return-visit", target.id, [
        selection(s, moment(s, ~T[10:00:00]), trainer)
      ])

    conn = staff_conn(s.owner, "growth-return@example.test")

    for {return_path, label} <- [
          {GrowthNavigation.path(org, :segments, branch, %{
             "segment" => segment.id,
             "after" => s.customer.id
           }), "К сегменту"},
          {GrowthNavigation.path(org, :segments, branch, %{
             "segment" => segment.id,
             "current" => "1",
             "name" => "Верон",
             "sort" => "name"
           }), "К сегменту"},
          {GrowthNavigation.path(org, :funnel, branch, %{"stage" => "retained"}), "К воронке"}
        ] do
      {:ok, source, _} = live(conn, return_path)

      render_click(element(source, "#client-open-#{target.id}"))
      card = source
      assert has_element?(card, "#growth-screen #customer-card")
      refute has_element?(card, "#crm-card")
      refute has_element?(card, "#operations-screen")

      refute has_element?(card, "#customer-search")
      card |> element("#customer-card nav a", "Заметки") |> render_click()
      card |> element("#customer-card nav a", "Визиты") |> render_click()

      {:ok, visit, _} =
        card |> element("a", "К записи") |> render_click() |> follow_redirect(conn)

      {:ok, card, _} =
        visit |> element("a", "Вернуться к клиенту") |> render_click() |> follow_redirect(conn)

      assert has_element?(card, "#customer-card a", label)

      render_click(element(card, "#customer-card a", label))
      assert_patch(card, return_path)
      refute has_element?(card, "#customer-card")
      if label == "К сегменту", do: assert(has_element?(card, "#crm-card"))
      assert has_element?(card, "a", target.name)
    end

    clients = OperationsNavigation.path(org, :clients, branch, %{"q" => "Верон"})
    {:ok, list, _} = live(conn, clients)
    list |> element("#client-name-#{target.id}", target.name) |> render_click()
    list |> element("#customer-card a", "К клиентской базе") |> render_click()
    assert_patch(list, clients)
  end

  test "growth screens exclude unconsented clients and retain attribution after disconnect" do
    alias Ritmica.{
      Analytics,
      Campaigns,
      CRM,
      Customers,
      Notifications,
      Organizations,
      PublicBooking,
      Publication
    }

    alias RitmicaWeb.GrowthNavigation

    previous = Application.get_env(:ritmica, :notification_adapter)
    Application.put_env(:ritmica, :notification_adapter, GrowthDeliveryAdapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :notification_adapter, previous),
        else: Application.delete_env(:ritmica, :notification_adapter)
    end)

    s = studio("growth-workplace")
    public!(s)
    trainer = performer(s)
    shift(s, trainer)
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id

    assert {:ok, _} =
             Organizations.set_blocks(s.operator.id, org, [:crm, :advertising, :online_booking])

    assert {:ok, excluded} =
             Customers.create(actor, org, branch, %{name: "Excluded", phone: "+79991234500"})

    assert {:ok, _} =
             Customers.record_consent(actor, org, s.customer.id, %{
               purpose: "marketing",
               policy_version: "1",
               granted: true
             })

    assert {:ok, _} = Notifications.configure(actor, org, :campaign, :sms, true)
    conn = staff_conn(s.owner, "growth-owner@example.test")

    assert {:ok, segments, _} = live(conn, GrowthNavigation.path(org, :segments, branch))

    render_click(segments |> element("#growth-open"))

    assert render_submit(
             form(segments, "#growth-segment", %{
               "segment_name" => "   ",
               "description" => "Текст",
               "visit_state" => "never"
             })
           ) =~ "Введите название длиной до 100 символов."

    render_submit(
      form(segments, "#growth-segment", %{
        "segment_name" => "Новый сегмент",
        "description" => "Проверка описания",
        "visit_state" => "never"
      })
    )

    assert {:ok, [%{enabled: false, description: "Проверка описания"} = segment]} =
             CRM.segments(actor, org)

    render_click(element(segments, "[phx-click=enable]"))
    assert {:ok, saved, _} = live(conn, GrowthNavigation.path(org, :segments, branch))
    render_click(element(saved, "#crm-open-#{segment.id}"))
    assert assert_patch(saved) =~ "segment=#{segment.id}"
    render_submit(element(saved, "#growth-audience"), %{"sort" => "name"})
    query = URI.decode_query(URI.parse(assert_patch(saved)).query)
    assert query["segment"] == to_string(segment.id)
    assert query["sort"] == "name"

    {:ok, listing, _} = live(conn, GrowthNavigation.path(org, :campaigns, branch))
    refute has_element?(listing, "[phx-click=channel]")

    {:ok, channels, _} =
      listing |> element("header a", "Настройки") |> render_click() |> follow_redirect(conn)

    sms = "[phx-click=channel][phx-value-channel=sms]"
    assert has_element?(channels, sms <> "[aria-checked=true]")
    channels |> element(sms) |> render_click()
    assert has_element?(channels, sms <> "[aria-checked=false]")
    channels |> element(sms) |> render_click()
    assert has_element?(channels, sms <> "[aria-checked=true]")
    refute has_element?(channels, "#growth-open, #growth-campaign-list")

    assert has_element?(
             channels,
             "header #branch-settings-tabs a[aria-current=page]",
             "Маркетинговые рассылки"
           )

    assert {:ok, campaigns, _} =
             live(conn, GrowthNavigation.path(org, :campaigns, branch, %{"new" => "1"}))

    preview =
      render_submit(
        form(campaigns, "#growth-campaign", %{
          "segment" => to_string(segment.id),
          "channel" => "sms",
          "body" => "Fixture"
        })
      )

    assert preview =~ "Запустить для 1"
    assert preview =~ "Нет согласия на маркетинг"

    assert {:ok, _} =
             Customers.record_consent(actor, org, excluded.id, %{
               purpose: "marketing",
               policy_version: "1",
               granted: true
             })

    assert render_click(element(campaigns, "#growth-launch")) =~ "Аудитория изменилась"
    assert {:ok, []} = Campaigns.list(actor, org)

    assert {:ok, _} =
             Customers.record_consent(actor, org, excluded.id, %{
               purpose: "marketing",
               policy_version: "1",
               granted: false
             })

    assert render_submit(
             form(campaigns, "#growth-campaign", %{
               "segment" => to_string(segment.id),
               "channel" => "sms",
               "body" => "Fixture"
             })
           ) =~ "Запустить для 1"

    render_click(element(campaigns, "#growth-launch"))
    assert {:ok, [campaign]} = Campaigns.list(actor, org)
    assert {:ok, preview} = Campaigns.preview(actor, org, segment.id, :sms, "Fixture")

    assert {:ok, repeated} =
             Campaigns.start(
               actor,
               org,
               campaign.request_key,
               segment.id,
               :sms,
               "Fixture",
               preview.fingerprint
             )

    assert repeated == campaign.id
    assert {:ok, [^campaign]} = Campaigns.list(actor, org)
    assert has_element?(campaigns, "#campaign-result-reason")

    render_change(element(campaigns, "#campaign-result-filters"), %{
      "campaign" => to_string(campaign.id),
      "reason" => "consent"
    })

    assert has_element?(campaigns, "#growth-campaign-result", "Excluded")
    assert render(campaigns) =~ "Нет согласия на маркетинг"

    assert {:ok,
            %{
              rows: [%{id: queued, status: :pending}, %{status: :skipped, skip_reason: "consent"}]
            }} =
             Campaigns.results(actor, org, campaign.id, nil, 10, 0)

    assert {:ok, %{rows: [%{skip_reason: "consent"}]}} =
             Campaigns.results(actor, org, campaign.id, nil, 10, 0, :asc, "consent")

    assert {:ok, %{rows: []}} =
             Campaigns.results(actor, org, campaign.id, nil, 10, 0, :asc, "destination")

    assert {:ok, %{rows: [%{counts: %{pending: 1, skipped: 1}}]}} =
             Campaigns.page(actor, org, nil)

    assert [_] = all_enqueued(worker: Campaigns.Worker)

    assert {:ok, _} =
             Customers.record_consent(actor, org, s.customer.id, %{
               purpose: "marketing",
               policy_version: "1",
               granted: false
             })

    assert :ok =
             perform_job(Campaigns.Worker, %{
               "version" => 1,
               "organization_id" => org,
               "recipient_id" => queued
             })

    assert render_click(campaigns, "refresh") =~ "Нет согласия на маркетинг"

    assert {:ok, %{rows: [%{status: :skipped, skip_reason: "consent"} | _]}} =
             Campaigns.results(actor, org, campaign.id, nil, 10, 0)

    assert {:ok, _} =
             Publication.save_draft(actor, org, %{
               "form_type" => nil,
               "consents" => [%{"purpose" => "analytics", "version" => "1", "required" => false}]
             })

    assert {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)

    assert {:ok, network, _} =
             live(conn, "/panel/companies/#{org}/network/channels/site?branch=#{branch}")

    assert {:ok, settings, _} =
             network
             |> element(~s(#work-sidebar-nav a[aria-label="Настройки"]))
             |> render_click()
             |> follow_redirect(conn)

    assert {:ok, connections, _} =
             settings
             |> element("main .studio-settings-grid a", "Рекламные подключения")
             |> render_click()
             |> follow_redirect(conn)

    assert has_element?(
             connections,
             ~s(#work-sidebar-nav a[aria-current=page]),
             "Настройки"
           )

    assert has_element?(connections, "ritmica-calendar[data-journal]")
    assert has_element?(campaigns, ~s(#work-sidebar-nav [aria-label="Продвижение"]))

    assert {:ok, legacy, _} =
             live(conn, "/panel/companies/#{org}/advertising/connections?branch=#{branch}")

    assert has_element?(legacy, "#growth-connection")

    assert has_element?(connections, "#growth-connections", "Подключений пока нет")

    for section <- [:sources, :conversions] do
      assert has_element?(
               connections,
               "#growth-connections a[href='#{GrowthNavigation.path(org, section, branch)}']"
             )
    end

    check = %{
      "intent" => "check",
      "secret_ref" => "DO_NOT_ECHO",
      "time_zone" => "Etc/UTC",
      "include_vat" => "false"
    }

    html = render_submit(connections, "connection", check)
    assert html =~ "Повторить проверку"
    refute html =~ "DO_NOT_ECHO"
    assert has_element?(connections, "#growth-connection [name=counter_id][aria-invalid=true]")

    assert render_submit(connections, "connection", Map.put(check, "counter_id", "321")) =~
             "Формат полей верный"

    assert {:ok, []} = Analytics.connections(actor, org)

    assert render_submit(
             form(connections, "#growth-connection", %{
               "counter_id" => "321",
               "secret_ref" => "TEST_YANDEX",
               "time_zone" => "Etc/UTC",
               "direct_login" => "fixture",
               "include_vat" => "false"
             })
           ) =~ "Счётчик №321"

    assert {:ok, [active]} = Analytics.connections(actor, org)

    assert render_submit(connections, "connection", Map.put(check, "counter_id", "456")) =~
             "Счётчик №321"

    assert {:ok, [^active]} = Analytics.connections(actor, org)

    assert render_submit(form(connections, "#growth-goals", %{"confirmed" => "booking"})) =~
             "Цели сохранены"

    request =
      s
      |> selection(moment(s, ~T[11:00:00]), trainer)
      |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
      |> Map.update!("starts_at", &DateTime.to_iso8601/1)

    assert {:ok, [visit]} =
             PublicBooking.book(s.org.slug, nil, "growth-tracking", %{
               "name" => "UTM Client",
               "phone" => "+79990001122",
               "requests" => [request],
               "consents" => %{"analytics" => true},
               "attribution" => %{
                 "utm_source" => "direct",
                 "campaign_id" => "701",
                 "yclid" => "12345"
               }
             })

    today = Date.utc_today()

    conversion_path =
      GrowthNavigation.path(org, :conversions, branch, %{
        "connection" => active.id,
        "from" => Date.add(today, -1),
        "to" => Date.add(today, 1),
        "before" => 999_999
      })

    assert {:ok, conversion_view, conversions} = live(conn, conversion_path)
    assert conversions =~ "direct"
    assert conversions =~ "/visits/#{visit}?"
    assert conversions =~ "В очереди"

    assert {:error, {:live_redirect, %{to: visit_path}}} =
             conversion_view |> element(~s(a[href*="/visits/#{visit}?"])) |> render_click()

    assert {:ok, visit_view, _} = live(conn, visit_path)

    assert {:error, {:live_redirect, %{to: ^conversion_path}}} =
             visit_view |> element("a", "Вернуться к конверсиям") |> render_click()

    sources_path =
      GrowthNavigation.path(org, :sources, branch, %{
        "connection" => active.id,
        "from" => Date.add(today, -1),
        "to" => today
      })

    assert {:ok, sources, _} = live(conn, sources_path)

    assert sources |> element("button", "Загрузить расходы") |> render_click() =~
             "Запрос на загрузку расходов поставлен в очередь"

    assert {:ok, %{imports: [%{connection_id: active_id}]}} =
             Analytics.activity(actor, org, active.id)

    assert active_id == active.id

    render_patch(
      connections,
      GrowthNavigation.path(org, :connections, branch, %{"disconnect" => active.id})
    )

    assert render_click(connections, "disconnect", %{"connection" => to_string(active.id)}) =~
             "Подключение отключено"

    assert {:ok, _, disconnected} = live(conn, GrowthNavigation.path(org, :connections, branch))
    assert disconnected =~ "Отключена"
    assert {:ok, _, history} = live(conn, conversion_path)
    assert history =~ "Визит №#{visit}"

    assert {:ok, category} = CRM.save_category(actor, org, "Постоянные")

    client_path =
      RitmicaWeb.OperationsNavigation.path(org, :clients, branch, %{
        "client" => s.customer.id,
        "tab" => "loyalty"
      })

    assert {:ok, client, _} = live(conn, client_path)

    assert render_submit(
             form(client, "#customer-classification", %{
               "category" => to_string(category.id)
             })
           ) =~ "Категория сохранена"

    assert {:ok, [%{category_id: category_id, stage: "new"}]} =
             CRM.search(actor, org, %{"name" => "Client", "lifecycle" => "new"})

    assert category_id == category.id

    assert {:ok, loyalty, _} =
             live(conn, GrowthNavigation.path(org, :loyalty, branch, %{"new" => "1"}))

    assert render_submit(
             form(loyalty, "#growth-discount", %{
               "customer" => to_string(s.customer.id),
               "service" => to_string(s.service.id),
               "name" => "Постоянным",
               "percent" => "10",
               "priority" => "0"
             })
           ) =~ "Скидка сохранена"

    refute has_element?(loyalty, "#growth-sheet")
    assert has_element?(loyalty, "#personal-discounts", s.service.name)
    render_click(element(loyalty, "#personal-discounts .table-action"))
    assert has_element?(loyalty, "#growth-discount", "Постоянным")
    assert render_submit(form(loyalty, "#growth-discount", priority: "2")) =~ "Скидка сохранена"
    assert has_element?(loyalty, "#personal-discounts tbody tr:only-child td:nth-child(5)", "2")

    assert {:ok, [discounted]} =
             Ritmica.Bookings.book(actor, org, "growth-discounted", s.customer.id, [
               selection(s, moment(s, ~T[13:00:00]), trainer)
             ])

    Ritmica.Repo.get!(Ritmica.Scheduling.Booking, discounted)
    |> Ecto.Changeset.change(
      starts_at: DateTime.add(DateTime.utc_now(), -3600),
      ends_at: DateTime.add(DateTime.utc_now(), -1800)
    )
    |> Ritmica.Repo.update!()

    assert {:ok, _} =
             Ritmica.Bookings.complete(actor, org, "growth-complete", discounted, "visited")

    assert {:ok, receipt, html} = live(conn, "/panel/companies/#{org}/visits/#{discounted}")
    assert html =~ "Постоянным (10%)"

    assert render_submit(
             form(receipt, "#visit-bonus-#{discounted}-form", %{
               "points" => "100",
               "reason" => "Первое занятие"
             })
           ) =~ "+100"

    assert {:ok, _, balance} = live(conn, client_path)
    assert balance =~ "Первое занятие"

    assert {:ok, %{rows: [entry], balance: 100, authors: authors, booking_branches: usage}} =
             CRM.bonus_page(actor, org, s.customer.id, 1)

    assert authors[actor] == s.owner.name
    assert usage[discounted] == branch
    assert balance =~ "bonus-event-#{entry.id}"
    assert {:ok, %{balance: 100}} = CRM.bonus_balance(actor, org, s.customer.id)

    for {section, query, origin} <- [
          {:campaigns, %{"campaign" => campaign.id}, "#growth-campaign-result"},
          {:loyalty, %{}, "#growth-screen tbody"},
          {:bonuses, %{}, "#bonus-filters"}
        ] do
      url = GrowthNavigation.path(org, section, branch, query)
      {:ok, view, _} = live(conn, url)
      render_click(element(view, "a[id^=client-open-]", ~r|^Client$|))
      assert has_element?(view, origin)
      assert has_element?(view, "#customer-card h2", s.customer.name)

      if section == :bonuses do
        assert has_element?(view, "#customer-bonus-balance")

        render_submit(
          form(view, "#customer-classification", %{
            "category" => to_string(category.id)
          })
        )

        assert has_element?(view, "#customer-card", "Категория сохранена")
      end

      render_click(element(view, "#customer-card [aria-label=Закрыть]"))
      assert_patch(view, url)
      refute has_element?(view, "#customer-card")
    end

    admin = account("Branch admin")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    admin_conn = staff_conn(admin, "growth-branch-admin@example.test")
    assert {:ok, _, denied} = live(admin_conn, GrowthNavigation.path(org, :connections, branch))
    assert denied =~ "Раздел недоступен"
    refute denied =~ "Счётчик №321"
  end
end

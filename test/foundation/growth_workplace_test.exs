defmodule Ritmica.GrowthWorkplaceTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.WorkplaceFixtures.Adapter

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  defmodule GrowthDeliveryAdapter do
    def send(:sms, _), do: {:delivered, "workplace-test"}
  end

  setup do
    previous = Application.get_env(:ritmica, :mail_adapter)
    Application.put_env(:ritmica, :mail_adapter, Adapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :mail_adapter, previous),
        else: Application.delete_env(:ritmica, :mail_adapter)
    end)
  end

  test "funnel counts distinct customers and only marked visits, independently of manual stages" do
    alias Ritmica.{Bookings, CRM, Organizations, Repo}
    s = studio("automatic-funnel")
    org = s.org.id
    actor = s.owner.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:crm])
    {:ok, _} = CRM.move_stage(actor, org, s.customer.id, "lost")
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
    Repo.update!(Ecto.Changeset.change(first, attendance: :arrived))
    assert load.("once").total == 1
    assert load.("repeat").rows == []
    Repo.update!(Ecto.Changeset.change(second, attendance: :arrived))
    result = load.("repeat")
    assert [%{bookings: 2, visits: 2}] = result.rows

    assert %{"all" => 1, "booked" => 1, "visited" => 1, "repeat" => 1, "once" => 0} =
             result.totals
  end

  test "client card and visit preserve the saved segment cursor and funnel stage" do
    alias Ritmica.{Bookings, CRM, Customers, Organizations}
    alias RitmicaWeb.{GrowthLive, OperationsLive}

    s = studio("growth-client-return")
    org = s.org.id
    branch = s.branch.id
    actor = s.owner.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:crm])

    {:ok, target} =
      Customers.create(actor, org, branch, %{name: "Вероника", phone: "+79991234001"})

    {:ok, _} = CRM.move_stage(actor, org, target.id, "retained")
    {:ok, segment} = CRM.save_segment(actor, org, "Удержанные", %{"stage" => "retained"})
    trainer = performer(s)
    shift(s, trainer)

    {:ok, [_]} =
      Bookings.book(actor, org, "growth-return-visit", target.id, [
        selection(s, moment(s, ~T[10:00:00]), trainer)
      ])

    conn = staff_conn(s.owner, "growth-return@example.test")

    for {return_path, label} <- [
          {GrowthLive.path(org, :segments, branch, %{
             "segment" => segment.id,
             "after" => s.customer.id
           }), "К сегменту"},
          {GrowthLive.path(org, :funnel, branch, %{"stage" => "retained"}), "К воронке"}
        ] do
      {:ok, source, _} = live(conn, return_path)

      {:ok, card, _} =
        source |> element("a", target.name) |> render_click() |> follow_redirect(conn)

      card |> element("#customer-card nav a", "Заметки") |> render_click()
      card |> element("#customer-card nav a", "Визиты") |> render_click()

      {:ok, visit, _} =
        card |> element("a", "К записи") |> render_click() |> follow_redirect(conn)

      {:ok, card, _} =
        visit |> element("a", "Вернуться к клиенту") |> render_click() |> follow_redirect(conn)

      assert has_element?(card, "#customer-card a", label)

      {:ok, returned, _} =
        card |> element("a", label) |> render_click() |> follow_redirect(conn, return_path)

      assert has_element?(returned, "a", target.name)
    end

    clients = OperationsLive.path(org, :clients, branch, %{"q" => "Верон"})
    {:ok, list, _} = live(conn, clients)
    list |> element("a", target.name) |> render_click()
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

    alias RitmicaWeb.GrowthLive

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

    assert {:ok, segments, _} = live(conn, GrowthLive.path(org, :segments, branch))

    render_click(segments |> element("#growth-open"))

    assert render_submit(form(segments, "#growth-segment", %{"segment_name" => "Новый сегмент"})) =~
             "Сегмент сохранён"

    assert {:ok, [segment]} = CRM.segments(actor, org)

    assert {:ok, saved, _} = live(conn, GrowthLive.path(org, :segments, branch))
    assert has_element?(saved, "#saved-segment")
    render_change(element(saved, "#saved-segments"), %{"segment" => to_string(segment.id)})
    assert assert_patch(saved) =~ "segment=#{segment.id}"
    render_submit(element(saved, "#growth-audience"), %{"sort" => "name"})
    query = URI.decode_query(URI.parse(assert_patch(saved)).query)
    assert query["segment"] == to_string(segment.id)
    assert query["sort"] == "name"

    assert {:ok, campaigns, _} =
             live(conn, GrowthLive.path(org, :campaigns, branch, %{"new" => "1"}))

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
    assert render(campaigns) =~ "Нет согласия на маркетинг"

    assert {:ok,
            %{
              rows: [%{id: queued, status: :pending}, %{status: :skipped, skip_reason: "consent"}]
            }} =
             Campaigns.results(actor, org, campaign.id, nil, 10, 0)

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
             live(conn, "/admin/organizations/#{org}/network/channels/site?branch=#{branch}")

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
             live(conn, "/admin/organizations/#{org}/advertising/connections?branch=#{branch}")

    assert has_element?(legacy, "#growth-connection")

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
      GrowthLive.path(org, :conversions, branch, %{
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
      GrowthLive.path(org, :sources, branch, %{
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
      GrowthLive.path(org, :connections, branch, %{"disconnect" => active.id})
    )

    assert render_click(connections, "disconnect", %{"connection" => to_string(active.id)}) =~
             "Подключение отключено"

    assert {:ok, _, disconnected} = live(conn, GrowthLive.path(org, :connections, branch))
    assert disconnected =~ "Отключена"
    assert {:ok, _, history} = live(conn, conversion_path)
    assert history =~ "Визит №#{visit}"

    assert {:ok, category} = CRM.save_category(actor, org, "Постоянные")

    client_path =
      RitmicaWeb.OperationsLive.path(org, :clients, branch, %{
        "client" => s.customer.id,
        "tab" => "loyalty"
      })

    assert {:ok, client, _} = live(conn, client_path)

    assert render_submit(
             form(client, "#customer-classification", %{
               "category" => to_string(category.id),
               "stage" => "retained"
             })
           ) =~ "Категория и этап сохранены"

    assert {:ok, [%{category_id: category_id, stage: "retained"}]} =
             CRM.search(actor, org, %{"name" => "Client", "stage" => "retained"})

    assert category_id == category.id

    assert {:ok, loyalty, _} = live(conn, GrowthLive.path(org, :loyalty, branch, %{"new" => "1"}))

    assert render_submit(
             form(loyalty, "#growth-discount", %{
               "customer" => to_string(s.customer.id),
               "service" => to_string(s.service.id),
               "name" => "Постоянным",
               "percent" => "10",
               "priority" => "0"
             })
           ) =~ "Скидка сохранена"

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

    assert {:ok, receipt, html} = live(conn, "/admin/organizations/#{org}/visits/#{discounted}")
    assert html =~ "Постоянным (10%)"

    assert render_submit(
             form(receipt, "#visit-bonus-#{discounted}-form", %{
               "points" => "100",
               "reason" => "Первое занятие"
             })
           ) =~ "+100"

    assert {:ok, _, balance} = live(conn, client_path)
    assert balance =~ "Первое занятие"
    assert {:ok, %{balance: 100}} = CRM.bonus_balance(actor, org, s.customer.id)

    admin = account("Branch admin")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    admin_conn = staff_conn(admin, "growth-branch-admin@example.test")
    assert {:ok, _, denied} = live(admin_conn, GrowthLive.path(org, :connections, branch))
    assert denied =~ "Раздел недоступен"
    refute denied =~ "Счётчик №321"
  end
end

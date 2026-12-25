defmodule Ritmica.FinanceWorkplaceTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2, work_conn: 3]

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "two payment tabs replay a partial refund once using the same operation key" do
    import Ritmica.AdminPaymentFixtures
    import Oban.Testing, only: [all_enqueued: 2]
    alias Ritmica.Payments.{Refund, Worker}
    alias Ritmica.Command
    alias RitmicaWeb.FinanceNavigation

    previous = Application.get_env(:ritmica, :payment_adapters)
    Application.put_env(:ritmica, :payment_adapters, %{"admin_fixture" => __MODULE__})

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :payment_adapters, previous),
        else: Application.delete_env(:ritmica, :payment_adapters)
    end)

    {s, store, trainer} = payment_studio("admin_fixture")
    {attempt, booking} = pending_payment(s, store, trainer, "tab-payment", ~T[10:00:00])
    conn = staff_conn(s.owner, "refund-tabs@example.test")

    pending_path =
      FinanceNavigation.path(s.org.id, :payments, s.branch.id, %{"detail" => attempt.id})

    {:ok, pending, _} = live(conn, pending_path)
    assert has_element?(pending, "#finance-sheet [role=status]", "без повторного списания")
    refute has_element?(pending, "#finance-refund-#{booking}")
    render_click(element(pending, "#finance-sheet [phx-click=refresh]"))
    prefix = Ritmica.OrganizationStorage.studio_prefix(s.org.id)
    assert Repo.aggregate(Ritmica.Payments.Attempt, :count, prefix: prefix) == 1
    complete_payment(attempt, store)
    render_click(element(pending, "#finance-sheet [phx-click=refresh]"))
    refute has_element?(pending, "#finance-sheet [role=status]", "без повторного списания")

    {:ok, first, _} = live(conn, FinanceNavigation.path(s.org.id, :payments, s.branch.id))
    first |> element("#finance-row-#{attempt.id}") |> render_click()
    detail_path = assert_patch(first)
    %{"op" => key} = detail_path |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    {:ok, second, _} = live(conn, detail_path)
    selector = "#finance-refund-#{booking}"

    for tab <- [first, second] do
      assert has_element?(tab, selector, "Доступно 1 500 ₽")
    end

    for tab <- [first, second] do
      tab
      |> form(selector, values: %{amount: "125,05", reason: "Частичный возврат"})
      |> render_submit()

      assert has_element?(tab, "ritmica-toast", "Операция сохранена.")
    end

    assert %{id: refund_id, amount_minor: 12_505, status: :pending} =
             Repo.get_by!(Refund, [attempt_id: attempt.id], prefix: prefix)

    command_key = "#{key}:#{booking}"

    assert %Command{key: ^command_key} =
             Repo.get_by!(Command, [operation: "payment.refund"], prefix: prefix)

    assert [job] =
             all_enqueued(Repo,
               worker: Worker,
               args: %{kind: "refund", organization_id: s.org.id}
             )

    assert job.args["id"] == refund_id
    assert :ok = Worker.perform(job)
    assert Repo.get!(Refund, refund_id, prefix: prefix).status == :succeeded

    assert {:ok, events} =
             Ritmica.Scheduling.Journal.booking_history(s.owner.id, s.org.id, booking)

    refunds = Enum.filter(events, &(&1.refund_id == refund_id))

    assert Enum.map(refunds, &{&1.kind, &1.refund_amount_minor}) == [
             refund_started: 12_505,
             refund_completed: 12_505
           ]

    assert {:ok, history, _} =
             live(conn, "/panel/companies/#{s.org.id}/visits/#{booking}?tab=history")

    for event <- refunds do
      assert has_element?(history, "#visit-event-#{event.id}", "Возврат №#{refund_id} · 125,05 ₽")
    end

    limited = account()
    grant(s.owner, s.org, limited, :admin, [s.branch])

    assert {:ok, hidden} =
             Ritmica.Scheduling.Journal.booking_history(limited.id, s.org.id, booking)

    assert Enum.all?(hidden, &(is_nil(&1.refund_id) and is_nil(&1.refund_amount_minor)))

    for tab <- [first, second] do
      tab |> element("button", "Обновить состояние") |> render_click()
      assert has_element?(tab, "p.finance-line", "Возврат №#{refund_id}")
      assert has_element?(tab, "p.finance-line strong", "125,05 ₽")
      assert has_element?(tab, selector, "Доступно 1 374,95 ₽")
    end
  end

  def create(:refund, _store, _key, payload) do
    {:ok, Map.merge(payload, %{"id" => "admin-fixture-refund", "status" => "succeeded"})}
  end

  test "issued balances survive filtering, history and a round trip through type settings" do
    alias Ritmica.{Organizations, Passes}
    alias RitmicaWeb.FinanceNavigation
    s = studio("issued-review")
    org = s.org.id
    actor = s.owner.id
    branch = s.branch.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:passes_and_gift_cards])
    conn = staff_conn(s.owner, "review@example.test")
    {:ok, active} = Passes.issue(actor, org, "active", s.customer.id, %{visits: 4})

    {:ok, expired} =
      Passes.issue(actor, org, "expired", s.customer.id, %{
        visits: 4,
        expires_at: DateTime.add(DateTime.utc_now(), -1, :day)
      })

    {:ok, before} = Passes.history(actor, org, expired.id)
    {:ok, page, _} = live(conn, FinanceNavigation.path(org, :passes, branch))
    assert has_element?(page, "#finance-entry-#{active.id}", "Действует")
    assert has_element?(page, "#finance-entry-#{expired.id}", "Срок истёк")
    render_submit(element(page, "#finance-benefit-filters"), %{"status" => "expired"})
    refute has_element?(page, "#finance-row-#{active.id}")

    {:ok, types, _} =
      page |> element("header a", "Настройки") |> render_click() |> follow_redirect(conn)

    render_change(element(types, "#finance-type-filters"), %{
      "name" => String.duplicate("Я", 120),
      "sort" => "reverse"
    })

    {:ok, issued, _} =
      types |> element("#finance-issued") |> render_click() |> follow_redirect(conn)

    refute has_element?(issued, "#finance-row-#{active.id}")
    render_click(element(issued, "#finance-row-#{expired.id}"))
    assert has_element?(issued, "#finance-sheet", "Срок истёк")
    render_click(element(issued, "#finance-sheet-panel-tab-history"))
    assert has_element?(issued, "#finance-history-rows", "Выдача")
    assert {:ok, ^before} = Passes.history(actor, org, expired.id)
    other = add_branch(s)

    {:ok, elsewhere, _} =
      live(conn, FinanceNavigation.path(org, :passes, other.id, %{"detail" => expired.id}))

    refute has_element?(elsewhere, ".finance-summary")
    desk = account("Reception")
    grant(s.owner, s.org, desk, :reception, [s.branch])

    {:ok, denied, _} =
      live(
        staff_conn(desk, "review-desk@example.test"),
        FinanceNavigation.path(org, :certificates, branch, %{"detail" => 1})
      )

    refute has_element?(denied, "#finance-open-issue")
    refute render(denied) =~ "₽"
  end

  test "loyalty navigation follows the enabled modules and preserves the branch" do
    alias Ritmica.Organizations
    alias RitmicaWeb.{FinanceNavigation, GrowthNavigation, LoyaltyNavigation}

    s = studio("loyalty-navigation")
    branch = add_branch(s)
    conn = staff_conn(s.owner, "owner-loyalty@example.test")
    path = LoyaltyNavigation.path(s.org.id, branch.id)

    assert {:ok, _} =
             Organizations.set_blocks(s.operator.id, s.org.id, [:crm, :passes_and_gift_cards])

    assert {:ok, hub, _} = live(conn, path)

    menu = "#work-sidebar-nav .work-nav-disclosure"
    assert has_element?(hub, menu <> " summary", "Лояльность")

    targets = [
      {"Акции", RitmicaWeb.StudioNavigation.path(s.org.id, "promotions", branch.id)},
      {"Персональные скидки", GrowthNavigation.path(s.org.id, :loyalty, branch.id)},
      {"Бонусы клиентов", GrowthNavigation.path(s.org.id, :bonuses, branch.id)}
    ]

    for {label, url} <- targets do
      assert has_element?(hub, menu <> " a[href='#{url}']", label)
      assert {:ok, page, _} = live(conn, url)

      assert has_element?(
               page,
               menu <> " details[open] + div a[aria-current=page][href='#{url}']",
               label
             )
    end

    refute has_element?(hub, "#work-sidebar-nav summary", "Абонементы и сертификаты")

    assert has_element?(
             hub,
             "article a[href='#{GrowthNavigation.path(s.org.id, :loyalty, branch.id)}']",
             "Настроить скидки"
           )

    for {kind, register, field} <- [
          {"certificate", :certificates, "nominal"},
          {"pass", :passes, "visits"}
        ] do
      create_path = FinanceNavigation.path(s.org.id, :types, branch.id, %{"new" => kind})
      catalog_path = FinanceNavigation.catalog_path(s.org.id, kind, branch.id)
      local_path = FinanceNavigation.path(s.org.id, :types, branch.id, %{"kind" => kind})
      register_path = FinanceNavigation.path(s.org.id, register, branch.id)
      assert has_element?(hub, menu <> " a[href='#{register_path}']")
      refute has_element?(hub, menu <> " a[href='#{local_path}']")
      {:ok, issued, _} = live(conn, register_path)
      assert has_element?(issued, "#finance-open-issue")
      refute has_element?(issued, "#finance-open-type")

      {:ok, page, _} =
        issued
        |> element("header a[href='#{local_path}']", "Настройки")
        |> render_click()
        |> follow_redirect(conn)

      assert has_element?(page, "#work-sidebar-nav a[aria-current=page]", "Настройки")

      assert has_element?(
               page,
               "#branch-settings-tabs a[aria-current=page][href='#{local_path}']"
             )

      assert {:error, {:live_redirect, %{to: ^local_path}}} = live(conn, catalog_path)
      assert has_element?(page, "#finance-open-type")

      assert has_element?(
               hub,
               "article a[href='#{FinanceNavigation.path(s.org.id, register, branch.id)}']"
             )

      assert {:ok, sheet, _} = live(conn, create_path)
      assert has_element?(sheet, "#finance-type-form input[name='values[#{field}]']")
    end

    admin = account("Desk")
    grant(s.owner, s.org, admin, :admin, [branch])
    desk = staff_conn(admin, "desk-loyalty@example.test")
    network = RitmicaWeb.NetworkWorkspace.path(s.org.id, :branches, branch.id)
    assert {:ok, directory, _} = live(conn, network)
    assert has_element?(directory, "#add_branch-trigger")
    settings_path = RitmicaWeb.NetworkWorkspace.path(s.org.id, :settings, branch.id)
    assert {:ok, settings, _} = live(conn, settings_path)
    refute has_element?(settings, "#editor-organization-new")
    assert has_element?(settings, "main nav h2", "Компания")
    profile_path = RitmicaWeb.NetworkWorkspace.path(s.org.id, "settings/profile", branch.id)

    assert {:ok, profile, _} =
             settings
             |> element(
               "main nav a[href='#{profile_path}']",
               "Профиль компании"
             )
             |> render_click()
             |> follow_redirect(conn)

    assert has_element?(profile, "#editor-organization-new")

    refute has_element?(
             profile,
             "header a[href='#{RitmicaWeb.StudioNavigation.path(s.org.id, :settings_index, branch.id)}']",
             "Назад к настройкам"
           )

    assert {:ok, denied, _} = live(desk, profile_path)
    refute has_element?(denied, "#editor-organization-new")
    assert {:ok, restricted, _} = live(desk, network)
    refute has_element?(restricted, "#editor-branch-new")

    assert {:ok, forbidden, _} =
             live(desk, FinanceNavigation.catalog_path(s.org.id, "certificate", branch.id))

    refute has_element?(forbidden, "#finance-open-type")
    assert {:ok, limited, _} = live(desk, path)
    refute has_element?(limited, "article a", "Настроить скидки")
    assert has_element?(limited, "article a", "Выданные сертификаты")

    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:crm])
    assert {:ok, crm, _} = live(conn, path)
    refute has_element?(crm, "article a", "Выданные абонементы")
    assert has_element?(crm, "main a", "Баланс клиента")
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [])
    assert {:error, {:live_redirect, %{to: "/panel"}}} = live(conn, path)
  end

  test "cash sale posts once and a gift issues a separate certificate without a cash entry" do
    alias Ritmica.{BenefitTypes, Organizations}
    alias Ritmica.Payments.{CashEntry, Certificate}
    alias RitmicaWeb.FinanceNavigation
    s = studio("certificate-at-counter")
    actor = s.owner.id
    org = s.org.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:payments, :passes_and_gift_cards])

    {:ok, [type]} =
      BenefitTypes.create(
        actor,
        org,
        "type",
        %{kind: :certificate, name: "Подарочный", currency: "RUB", nominal_minor: 150_000},
        %{expires_on: nil, partial: true, combine: true}
      )

    conn = staff_conn(s.owner, "certificate-counter@example.test")

    for mode <- ["sell", "issue"] do
      {:ok, view, _} =
        live(conn, FinanceNavigation.path(org, :certificates, s.branch.id, %{"new" => mode}))

      sale = form(view, "#finance-issue", values: %{customer: s.customer.id, type: type})
      assert render_submit(sale) =~ "Операция сохранена"
      assert render_submit(sale) =~ "Операция сохранена"
    end

    {:ok, stale, _} =
      live(conn, FinanceNavigation.path(org, :certificates, s.branch.id, %{"new" => "sell"}))

    pending = form(stale, "#finance-issue", values: %{customer: s.customer.id, type: type})

    assert {:ok, _} =
             Ritmica.LoyaltyScope.visibility(
               actor,
               org,
               s.branch.id,
               BenefitTypes.Type,
               type,
               false
             )

    assert render_submit(pending) =~ "Объект недоступен"
    assert Repo.aggregate(Certificate, :count) == 2
    assert [%{amount_minor: 150_000}] = Repo.all(CashEntry)
  end

  test "finance sheets apply benefits, accept the balance and review a receipt and idempotent refund" do
    alias Ritmica.{BenefitTypes, Bookings, Organizations, Payments, Registries, Repo}
    alias Ritmica.Payments.{CashEntry, Receipt, Refund}
    alias RitmicaWeb.FinanceNavigation

    s = studio("stage-seven-finance")
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, _} =
             Organizations.set_blocks(s.operator.id, org, [:payments, :passes_and_gift_cards])

    conn = staff_conn(s.owner, "finance-owner@example.test")
    types_path = FinanceNavigation.path(org, :types, branch, %{"new" => "pass"})
    assert {:ok, types, _} = live(conn, types_path)

    assert types
           |> form("#finance-type-form",
             values: %{
               kind: "pass",
               name: "Pilates x 3",
               visits: "3",
               currency: "RUB"
             }
           )
           |> render_submit() =~ "Pilates x 3"

    assert {:ok, []} = BenefitTypes.list(actor, org)
    assert {:ok, [%{owner_branch_id: ^branch} = template]} = BenefitTypes.list(actor, org, branch)
    issue_path = FinanceNavigation.path(org, :passes, branch, %{"new" => "issue"})
    assert {:ok, issue, _} = live(conn, issue_path)

    assert issue
           |> form("#finance-issue", values: %{customer: s.customer.id, type: template.id})
           |> render_submit() =~ "Операция сохранена"

    assert {:ok, another} =
             Ritmica.Customers.create(actor, org, branch, %{
               name: "Другой клиент",
               phone: "+79991234568"
             })

    assert issue
           |> form("#finance-issue", values: %{customer: another.id, type: template.id})
           |> render_change()

    assert issue
           |> form("#finance-issue", values: %{customer: another.id, type: template.id})
           |> render_submit() =~ "Операция сохранена"

    assert issue
           |> form("#finance-issue", values: %{customer: another.id, type: template.id})
           |> render_submit() =~ "Операция сохранена"

    assert {:ok, %{rows: [%{id: other_pass, available: 3}]}} =
             Registries.list(actor, org, :passes, %{branch_id: branch, customer_id: another.id})

    assert {:ok, %{entries: [%{delta: 3}]}} = Ritmica.Passes.history(actor, org, other_pass)

    customer_path =
      RitmicaWeb.OperationsNavigation.path(org, :clients, branch, %{
        "client" => another.id,
        "tab" => "products"
      })

    {:ok, customer_card, _} = live(conn, customer_path)

    {:ok, pass_card, _} =
      customer_card
      |> element("#customer-passes-#{other_pass}")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(
             pass_card,
             "#finance-sheet .schedule-drawer-back[href='#{customer_path}']"
           )

    render_click(element(pass_card, "#finance-sheet-panel-tab-notes"))

    assert render_submit(element(pass_card, "#pass-note"), %{"body" => "Продление"}) =~
             "Продление"

    render_click(element(pass_card, "#finance-sheet-panel-tab-history"))
    assert has_element?(pass_card, "#finance-history-rows", "Выдача")

    assert {:ok, [pass_visit]} =
             Bookings.book(actor, org, "visit-covered-by-pass", s.customer.id, [
               selection(s, moment(s, ~T[11:00:00]), trainer)
             ])

    assert {:ok, [card_visit]} =
             Bookings.book(actor, org, "visit-partially-covered", s.customer.id, [
               selection(s, moment(s, ~T[13:00:00]), trainer)
             ])

    assert {:ok, pass_ui, _} = live(conn, "/panel/companies/#{org}/visits/#{pass_visit}")
    assert has_element?(pass_ui, ".saved-visit-switcher input[value=payment]")
    assert has_element?(pass_ui, "#visit-finance", "К оплате")
    desk = account("Restricted desk")
    grant(s.owner, s.org, desk, :reception, [s.branch])

    assert {:ok, restricted, _} =
             live(
               staff_conn(desk, "no-finance@example.test"),
               "/panel/companies/#{org}/visits/#{pass_visit}"
             )

    assert has_element?(restricted, "#visit-sheet")
    refute has_element?(restricted, "[name=visit-panel][value=payment]")
    refute has_element?(restricted, "#visit-finance")
    refute render(element(restricted, "#visit-sheet")) =~ "₽"
    refute render(element(restricted, "#visit-sheet")) =~ "К оплате"
    assert pass_ui |> form("#visit-finance-pass") |> render_submit() =~ "Зарезервировано"

    assert {:ok, %{rows: [%{available: 2}]}} =
             Registries.list(actor, org, :passes, %{branch_id: branch, customer_id: s.customer.id})

    assert {:ok, certificate} =
             Ritmica.Certificates.issue(actor, org, "card", s.customer.id, 50_000, "RUB", %{
               expires_on: nil,
               partial: true,
               combine: true
             })

    assert {:ok, card_ui, _} = live(conn, "/panel/companies/#{org}/visits/#{card_visit}")

    assert card_ui
           |> form("#visit-finance-certificate", values: %{credit: "400,00"})
           |> render_submit() =~ "Зачёт сертификата"

    journal = "/panel/companies/#{org}/locations/#{branch}/journal?view=list&day=#{s.day}"
    assert {:ok, _, paid_html} = live(conn, journal <> "&payment_status=paid")
    assert paid_html =~ "/visits/#{pass_visit}"
    refute paid_html =~ "/visits/#{card_visit}"
    assert {:ok, _, unpaid_html} = live(conn, journal <> "&payment_status=unpaid")
    assert unpaid_html =~ "/visits/#{card_visit}"

    assert card_ui |> form("#visit-finance-cash") |> render_submit() =~ "Оплата на месте"

    {:ok, review, _} =
      live(
        conn,
        FinanceNavigation.path(org, :certificates, branch, %{"detail" => certificate.id})
      )

    assert has_element?(review, "#finance-sheet", "Частично использован")
    assert has_element?(review, ".finance-summary", "Получатель")
    assert has_element?(review, ".finance-summary", "Покупатель")
    assert has_element?(review, ".finance-summary", "Нет данных о получении письма")

    assert {:ok, %{certificate: %{available_minor: 10_000}, entries: entries}} =
             Ritmica.Certificates.history(actor, org, certificate.id)

    assert Enum.map(entries, & &1.delta_minor) == [50_000, -40_000]

    assert {:ok, [%{amount_minor: 110_000} = cash]} = Payments.journal(actor, org, branch)

    assert {:ok, payments, _} = live(conn, FinanceNavigation.path(org, :payments, branch))

    assert payments
           |> form("#finance-filters", %{from: Date.to_iso8601(Date.utc_today() |> Date.add(-1))})
           |> render_submit() =~ "Финансовые операции"

    assert assert_patch(payments) =~ "from="

    assert payments |> element("#finance-row-#{cash.attempt_id}") |> render_click() =~
             "Оформить возврат"

    assert has_element?(payments, "#finance-sheet", "Зачёт сертификата")
    assert has_element?(payments, "#finance-sheet", "400 ₽")
    assert has_element?(payments, "#finance-sheet", "1 100 ₽")
    assert has_element?(payments, "#finance-sheet", "Дата операции")
    assert has_element?(payments, "#finance-sheet", "Pilates")
    assert has_element?(payments, "#finance-sheet", "Возвраты по платежу №#{cash.attempt_id}")

    refund_selector = "#finance-refund-#{card_visit}"
    refund_values = %{amount: "100", reason: "Возврат на месте"}
    operation_path = assert_patch(payments)

    assert payments
           |> form(refund_selector, values: %{refund_values | amount: "5000"})
           |> render_submit() =~ "Сумма превышает доступный остаток"

    assert payments |> form(refund_selector, values: refund_values) |> render_submit() =~
             "Операция сохранена"

    assert {:ok, remounted, _} = live(conn, operation_path)

    assert remounted |> form(refund_selector, values: refund_values) |> render_submit() =~
             "Операция сохранена"

    assert {:ok, %{entries: [%{refundable_minor: 100_000, refunds: [%{amount_minor: 10_000}]}]}} =
             Payments.operation_details(actor, org, branch, cash.attempt_id)

    assert Repo.aggregate(Refund, :count) == 1
    assert Repo.aggregate(CashEntry, :count) == 2

    Repo.get_by!(CashEntry, kind: :refund)
    |> Ecto.Changeset.change(inserted_at: cash.inserted_at)
    |> Repo.update!()

    Repo.get_by!(Receipt, kind: :refund)
    |> Ecto.Changeset.change(inserted_at: Repo.get_by!(Receipt, kind: :settlement).inserted_at)
    |> Repo.update!()

    journal_filters = %{from: cash.inserted_at, until: nil, after_id: 0, source: :cash}

    assert {:ok, %{rows: [^cash, refund], next: nil}} =
             Payments.journal(actor, org, branch, journal_filters)

    assert refund.kind == :refund

    {:ok, cash_view, _} = live(conn, FinanceNavigation.path(org, :cash, branch))
    assert has_element?(cash_view, "#finance-entry-#{cash.id} .finance-number", "1 100 ₽")
    assert has_element?(cash_view, "#finance-entry-#{refund.id} .finance-number", "−100 ₽")

    assert {:ok, [^cash, ^refund]} = Payments.journal(actor, org, branch)

    assert {:ok, %{rows: [^refund], next: nil}} =
             Payments.journal(actor, org, branch, %{journal_filters | after_id: cash.id})

    assert {:ok, %{rows: [], next: nil}} =
             Payments.journal(actor, org, branch, %{journal_filters | source: :online})

    assert {:ok, %{rows: [receipt, _]}} =
             Registries.list(actor, org, :receipts, %{branch_id: branch})

    opts = %{branch_id: branch, limit: 1}

    assert {:ok, %{rows: [^receipt], next: cursor, order: :id}} =
             Registries.list(actor, org, :receipts, opts)

    assert cursor == receipt.id

    assert {:ok, %{rows: [last_receipt], next: nil}} =
             Registries.list(actor, org, :receipts, Map.put(opts, :after_id, cursor))

    assert last_receipt.inserted_at == receipt.inserted_at
    assert last_receipt.id > cursor

    assert {:ok, %{rows: [], next: nil}} =
             Registries.list(actor, org, :receipts, Map.put(opts, :after_id, last_receipt.id))

    assert {:ok, receipts, _} =
             live(conn, FinanceNavigation.path(org, :receipts, branch, %{"detail" => receipt.id}))

    assert has_element?(receipts, "th", "Номинал чека")

    assert receipts
           |> form("#finance-receipt", values: %{number: "external-receipt-1"})
           |> render_submit() =~ "external-receipt-1"

    other = studio("stage-seven-other-organization")
    assert {:ok, _} = Organizations.set_blocks(other.operator.id, other.org.id, [:payments])

    assert {:ok, %{rows: [], next: nil}} =
             Payments.journal(other.owner.id, other.org.id, other.branch.id, journal_filters)

    other_conn = staff_conn(other.owner, "different-finance-owner@example.test")

    assert {:ok, _, denied} =
             live(
               other_conn,
               FinanceNavigation.path(org, :payments, branch, %{"detail" => cash.attempt_id})
             )

    assert denied =~ "Нет доступа"
    refute denied =~ "Возврат на месте"
    branch2 = add_branch(s, "Соседний локация")

    cash_path =
      FinanceNavigation.path(org, :cash, branch, %{"source" => "cash", "after" => cash.id})

    assert {:ok, ledger, _} = live(conn, cash_path)
    render_click(element(ledger, "#finance-row-#{refund.id}"))
    assert assert_patch(ledger) =~ "cash_entry=#{refund.id}"
    assert has_element?(ledger, ~s([data-return-focus="finance-row-#{refund.id}"]))
    render_click(element(ledger, "[data-group-close]"))
    assert_patch(ledger, cash_path)
    assert has_element?(ledger, "#finance-row-#{refund.id}")
    assert {:ok, _, empty} = live(conn, FinanceNavigation.path(org, :cash, branch2.id))
    assert empty =~ "По выбранным параметрам записей нет"

    operator_conn = work_conn(s.operator, "finance-operator@example.test", "operator")
    stores = RitmicaWeb.StoreNavigation.path(org)
    assert {:ok, _, stores_html} = live(conn, stores)
    assert stores_html =~ "Проверить и сохранить"

    assert {:ok, _, old_page} =
             live(operator_conn, "/admin/companies/#{org}/payment-stores")

    refute old_page =~ "finance-register-store"
    assert {:error, {:redirect, %{to: "/panel/sign-in"}}} = live(operator_conn, stores)
    assert {:error, {:redirect, %{to: "/panel/sign-in"}}} = live(operator_conn, cash_path)
  end

  defmodule ShopInfo do
    def get("https://api.yookassa.ru/v3/me", [_auth]),
      do: {:ok, %{"account_id" => "123", "test" => true, "status" => "enabled"}}
  end

  test "only authorized studio staff can connect verified credentials and rotate them in place" do
    alias Ritmica.{Organizations, Payments}
    alias Ritmica.Payments.YooKassa
    s = studio("store-credentials")
    admin = account("Reception")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    org = s.org.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:payments])
    Application.put_env(:ritmica, :yookassa_merchant_http, ShopInfo)
    on_exit(fn -> Application.delete_env(:ritmica, :yookassa_merchant_http) end)
    connect = fn actor, key, mode -> Payments.connect_store(actor, org, "123", key, mode, nil) end
    assert {:error, :forbidden} = connect.(admin.id, "sample", "test")
    assert {:error, :shop_mode_mismatch} = connect.(s.owner.id, "sample", "live")
    assert {:ok, store} = connect.(s.owner.id, "first", "test")
    assert store.secret_ref == nil
    assert store.encrypted_key != "first"
    assert {:error, :forbidden} = Payments.change_store_active(admin.id, org, store.id, true)
    assert {:ok, _} = Payments.change_store_active(s.owner.id, org, store.id, true)

    assert {:ok, :admin} =
             Ritmica.Identity.update_role(
               s.org.created_by_id,
               org,
               :admin,
               %{"payment_stores" => true},
               :any
             )

    assert {:ok, updated} = connect.(admin.id, "replacement", "test")
    outsider = studio("outside-shop")
    assert {:error, :forbidden} = connect.(outsider.owner.id, "outsider", "test")

    assert updated.id == store.id && updated.webhook_token == store.webhook_token &&
             updated.active

    assert {:ok, "replacement"} = YooKassa.secret(updated)
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [])
    assert {:error, :block_disabled} = connect.(s.owner.id, "other", "test")
  end

  test "cash search separates namesakes by ledger entry and keeps names out of the URL" do
    alias Ritmica.{Organizations, Customers, Bookings, Payments}
    alias RitmicaWeb.FinanceNavigation
    s = studio("cash-people")
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id
    trainer = performer(s)
    shift(s, trainer)
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:payments])

    people =
      for hour <- [10, 13] do
        {:ok, person} = Customers.create(actor, org, branch, %{name: "Иванова Анна"})

        {:ok, [booking]} =
          Bookings.book(actor, org, "visit-#{hour}", person.id, [
            selection(s, moment(s, Time.new!(hour, 0, 0)), trainer)
          ])

        {:ok, _} = Payments.charge(actor, org, "charge-#{hour}", [booking], :cash, nil)
        person
      end

    {:ok, [first, second]} = Payments.journal(actor, org, branch)
    conn = staff_conn(s.owner, "namesakes@example.test")
    {:ok, view, _} = live(conn, FinanceNavigation.path(org, :cash, branch))
    render_change(view, "cash-search", %{"q" => "иванов"})

    for row <- [first, second] do
      assert has_element?(view, "#cash-customer", "Иванова Анна · операция №#{row.id}")
    end

    render_change(view, "cash-search", %{"q" => "нет совпадений"})
    assert has_element?(view, "#finance-options", "Совпадений нет")

    render_submit(view, "filters", %{
      "customer" => to_string(hd(people).id),
      "actor" => to_string(actor),
      "q" => "иванов"
    })

    query = assert_patch(view) |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert query["customer"] == to_string(hd(people).id)
    assert query["actor"] == to_string(actor)
    refute Map.has_key?(query, "q")
    assert has_element?(view, "#finance-entry-#{first.id}")
    refute has_element?(view, "#finance-entry-#{second.id}")
    other = add_branch(s, "Пустая касса")
    {:ok, _, html} = live(conn, FinanceNavigation.path(org, :cash, other.id))
    refute html =~ "Иванова Анна"
  end

  test "reversed dates stay editable in all three financial registers" do
    alias Ritmica.Organizations
    alias RitmicaWeb.FinanceNavigation

    s = studio("finance-invalid-period")
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:payments])
    conn = staff_conn(s.owner, "finance-period@example.test")
    invalid = %{"from" => "2026-12-05", "until" => "2026-12-04"}
    corrected = %{invalid | "until" => "2026-12-05"}

    for section <- [:payments, :cash, :receipts] do
      base = FinanceNavigation.path(s.org.id, section, s.branch.id)
      invalid_path = FinanceNavigation.path(s.org.id, section, s.branch.id, invalid)
      valid_path = FinanceNavigation.path(s.org.id, section, s.branch.id, corrected)

      {:ok, view, _} = live(conn, base)
      view |> form("#finance-filters", invalid) |> render_submit()
      assert_patch(view, invalid_path)

      {:ok, reopened, _} = live(conn, invalid_path)
      assert has_element?(reopened, "input[name=from][value='2026-12-05']")
      assert has_element?(reopened, "input[name=until][value='2026-12-04'][aria-invalid=true]")
      assert has_element?(reopened, "#finance-filters [role=alert]", "Дата окончания")
      refute has_element?(reopened, "[aria-label=Реестр]")

      reopened |> form("#finance-filters", %{"until" => "2026-12-05"}) |> render_submit()
      assert_patch(reopened, valid_path)
      assert has_element?(reopened, "[aria-label=Реестр]")
    end
  end
end

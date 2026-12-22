defmodule Ritmica.ArchitecturePerformanceTest do
  use ExUnit.Case, async: false
  import Ritmica.TestFixtures
  import Ecto.Query, only: [from: 2]
  alias Ritmica.Repo

  setup do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true, ownership_timeout: 590_000)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
  end

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures
  alias Ritmica.{Bookings, Customers, Notes, Organizations, Passes, QueryProbe}
  alias Ritmica.Payments.Pass
  alias RitmicaWeb.{OperationsNavigation, FinanceNavigation}
  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  test "active workplace screens keep hidden histories and campaigns unloaded" do
    s = studio("screen-budget")
    o = s.org.id
    b = s.branch.id

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, o, [:payments, :passes_and_gift_cards, :crm])

    conn = staff_conn(s.owner, "screens@example.test")
    op = work_conn(s.operator, "screens-op@example.test", "operator")
    root = "/panel/companies/#{o}/locations/#{b}"

    for {c, path, title, budget} <- [
          {conn, root <> "/journal?day=2026-12-18&grouping=spaces", "Расписание", 206},
          {conn, root <> "/work-schedule", "График работы", 94},
          {op, "/admin", "Компании", 18},
          {conn, FinanceNavigation.path(o, :passes, b), "Выданные абонементы", 128},
          {conn, RitmicaWeb.GrowthNavigation.path(o, :categories, b), "Категории", 92}
        ] do
      {response, _, http} = QueryProbe.capture(fn -> get(c, path) end)
      {{:ok, v, _}, _, connected} = QueryProbe.capture(fn -> live(response) end)
      qs = http ++ connected
      assert http != [] and connected != []
      assert has_element?(v, "h1", title)
      assert length(qs) <= budget

      refute Enum.any?(
               qs,
               &(QueryProbe.source(&1) in ~w(pass_entries campaign_recipients campaigns customer_segments))
             )
    end
  end

  test "operator and payroll directories enforce access and stable page boundaries" do
    alias Ritmica.{Payroll, Counterparties}
    s = studio("page-directories")
    o = s.org.id
    a = s.owner.id
    op = s.operator.id
    {:ok, _} = Organizations.set_blocks(op, o, [:reports_and_payroll])
    other = account().id
    assert {:error, _} = Organizations.operator_page(a, "", 1)
    assert {:error, _} = Counterparties.directory_page(a, 1)
    assert {:error, _} = Payroll.rule_page(other, o, %{})
    assert {:ok, %{rows: []}} = Organizations.operator_page(op, "%_", 1)
    assert {:ok, %{rows: [org]}} = Organizations.operator_page(op, String.upcase(s.org.name), 1)
    assert org.id == o
    branches = for n <- 1..30, do: add_branch(s, "Branch #{n}")
    selected = List.first(branches)
    assert {:ok, %{rows: rows, more: true}} = Organizations.branch_page(op, o, 1, nil)
    assert length(rows) == 30

    assert {:ok, %{rows: [last], selected: direct}} =
             Organizations.branch_page(op, o, 2, selected.id)

    assert direct.id == selected.id
    refute Enum.any?(rows, &(&1.id == last.id))

    ids =
      for n <- 1..31 do
        {:ok, rule} = Payroll.create_rule(a, o, %{name: "Rule #{n}", starts_on: ~D[2026-01-01]})
        rule.id
      end

    for sort <- ["date", "unknown"] do
      {:ok, first} = Payroll.rule_page(a, o, %{"sort" => sort})
      {:ok, last} = Payroll.rule_page(a, o, %{"sort" => sort, "page" => "2"})
      assert first.more and not last.more
      assert Enum.map(first.rows ++ last.rows, & &1.id) == ids
    end
  end

  test "equal names, search, scope changes and stale cursors on customers, CRM and waitlist" do
    alias Ritmica.{CRM, Waitlist, NetworkRecords}
    s = studio("same-names")
    o = s.org.id
    a = s.owner.id
    b = s.branch.id
    east = add_branch(s)
    admin = account()
    grant(s.owner, s.org, admin, :admin, [s.branch])
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])
    {:ok, hidden} = Customers.create(a, o, east.id, %{name: "Repeat"})
    now = DateTime.utc_now()

    {61, rows} =
      Repo.insert_all(
        Customers.Customer,
        for(
          _ <- 1..61,
          do: %{
            organization_id: o,
            branch_id: b,
            name: "Repeat",
            inserted_at: now,
            updated_at: now
          }
        ),
        returning: [:id]
      )

    ids = Enum.sort(Enum.map(rows, & &1.id))
    {:ok, segment} = CRM.save_segment(a, o, "All", %{"name" => "Repeat", "branch_id" => b})

    for read <- [
          &Customers.search(admin.id, o, b, {:name, "Repeat"}, 30, &1, :name),
          &CRM.search_page(a, o, %{"name" => "Repeat", "branch_id" => b}, &1, :name),
          &CRM.segment_members(a, o, segment.id, 30, &1, :name),
          &CRM.bonus_balances(a, o, b, "Repeat", &1, :name)
        ] do
      {:ok, first} = read.(0)
      {:ok, second} = read.(first.next)
      {:ok, third} = read.(second.next)
      assert [30, 30, 1] == Enum.map([first, second, third], &length(&1.rows))
      assert ids == Enum.map(first.rows ++ second.rows ++ third.rows, & &1.id)
      assert {:ok, ^first} = read.(0)
      refute third.next
    end

    assert {:error, _} = Customers.search(admin.id, o, east.id, {:name, "Repeat"})
    assert {:error, _} = CRM.bonus_balances(admin.id, o, east.id, nil, 0)

    for id <- [hidden.id | ids] do
      {:ok, _} = CRM.set_discount(a, o, id, s.service.id, "Same", 5, 1, false)
    end

    for order <- ["priority", "name"] do
      actual =
        for n <- 1..3, reduce: [] do
          acc ->
            {:ok, page} = CRM.discounts(a, o, %{"branch_id" => b, "name" => "Rep"}, order, n)
            acc ++ Enum.map(page.rows, fn {_, c} -> c.id end)
        end

      assert actual == ids
    end

    for n <- 1..3 do
      {:ok, page} =
        NetworkRecords.list(a, o, :customers, %{
          "location" => to_string(b),
          "customer_name" => "Repeat",
          "sort" => "customer",
          "page" => to_string(n)
        })

      assert Enum.map(page.rows, & &1.id) == Enum.slice(ids, (n - 1) * 30, 30)
    end

    {61, entries} =
      Repo.insert_all(
        Waitlist.Entry,
        for(
          id <- ids,
          do: %{
            organization_id: o,
            branch_id: b,
            customer_id: id,
            service_id: s.service.id,
            from_date: s.day,
            to_date: s.day,
            inserted_at: now,
            updated_at: now
          }
        ),
        returning: [:id]
      )

    last = List.last(entries).id

    for sort <- ["customer", "date", "service"] do
      {:ok, first} = Waitlist.overview_page(a, o, b, sort, 1, last)
      assert first.selected.id == last
      assert Enum.map(first.rows, & &1.id) == Enum.take(Enum.map(entries, & &1.id), 30)
      assert {:ok, %{rows: [%{id: ^last}]}} = Waitlist.overview_page(a, o, b, sort, 3, nil)
    end

    {:ok, _} = Waitlist.close(a, o, last)

    assert {:ok, %{page: 2, more: false, selected: nil}} =
             Waitlist.overview_page(a, o, b, "date", 3, last)

    assert {:error, _} = Waitlist.overview_page(admin.id, o, east.id, "date", 1, last)
    path = OperationsNavigation.path(o, :clients, b, %{"q" => "Repeat", "sort" => "name"})
    conn = staff_conn(s.owner, "list-navigation@example.test")
    {:ok, v, _} = live(conn, path)
    render_click(element(v, "#customer-pages-nav-next"))
    assert_patch(v)
    render_click(element(v, "#customer-pages-nav-next"))
    third = assert_patch(v)
    {:ok, direct, _} = live(conn, third)
    assert has_element?(direct, "#client-#{List.last(ids)}")
    render_click(element(direct, "#customer-pages-nav-prev"))
    assert has_element?(direct, "#client-#{Enum.at(ids, 30)}")
    render_patch(direct, String.replace(third, "branch=#{b}", "branch=#{east.id}"))
    assert has_element?(direct, "#client-#{hidden.id}")
    refute has_element?(direct, "#customer-pages nav")
    render_patch(direct, String.replace(third, "sort=name", "sort=newest"))
    assert has_element?(direct, "#client-#{List.last(ids)}")
    refute has_element?(direct, "#customer-pages-nav-prev")

    Repo.update_all(from(c in Customers.Customer, where: c.id == ^List.last(ids)),
      set: [name: "Removed"]
    )

    render_patch(v, third)
    assert has_element?(v, "#client-#{Enum.at(ids, 30)}")
  end

  test "product pages bind only visible booking references, keep full ledgers and reload either way" do
    alias Ritmica.{Certificates, Payments}
    s = studio("product-pages")
    a = s.owner.id
    o = s.org.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:payments, :passes_and_gift_cards])
    {:ok, pass} = Passes.issue(a, o, "pass", s.customer.id, %{visits: 1})

    {:ok, card} =
      Certificates.issue(a, o, "cert", s.customer.id, 1000, "RUB", %{
        expires_on: nil,
        partial: true,
        combine: true
      })

    admin = account()
    grant(s.owner, s.org, admin, :admin, [s.branch])
    other = add_branch(s)
    {:ok, hidden} = Customers.create(a, o, other.id, %{name: "Outside"})
    trainer = performer(s, "Other", other)
    shift(s, trainer, %{}, other)
    east = %{s | branch: other}

    {:ok, [booking]} =
      Bookings.book(a, o, "hidden", hidden.id, [
        selection(east, moment(east, ~T[10:00:00]), trainer)
      ])

    now = DateTime.utc_now()
    conn = staff_conn(s.owner, "product-pages@example.test")
    limited_conn = staff_conn(admin, "limited-pages@example.test")

    for {kind, mod, schema, key, delta, id, source} <- [
          {:passes, Passes, Payments.PassEntry, :pass_id, :delta, pass.id, "pass_entries"},
          {:certificates, Certificates, Payments.CertificateEntry, :certificate_id, :delta_minor,
           card.id, "certificate_entries"}
        ] do
      rows =
        for n <- 1..60 do
          %{
            key => id,
            delta => 0,
            operation: "correct:#{n}",
            actor_id: a,
            organization_id: o,
            inserted_at: now,
            updated_at: now,
            booking_id: if(n <= 30, do: booking)
          }
        end

      Repo.insert_all(schema, rows)
      {{:ok, all}, _, qs} = QueryProbe.capture(fn -> mod.history(a, o, id) end)
      assert Enum.any?(qs, &(QueryProbe.source(&1) == source and &1.rows == 61))
      assert all.booking_branches[booking] == other.id

      pages =
        for n <- [1, 2, 3, 2, 1] do
          {{:ok, page}, _, queries} = QueryProbe.capture(fn -> mod.history_page(a, o, id, n) end)
          assert [read] = Enum.filter(queries, &(QueryProbe.source(&1) == source))
          assert read.rows == if(n == 3, do: 1, else: 31)
          assert read.sql =~ "LIMIT"
          assert page.more == n < 3
          assert page.authors[a] == s.owner.name
          assert Map.has_key?(page.booking_branches, booking) == (n == 2)
          page.entries
        end

      assert [first, second, last, second, first] = pages
      assert Enum.reverse(all.entries) == first ++ second ++ last
      assert {:ok, %{booking_branches: %{}} = scoped} = mod.history_page(admin.id, o, id, 2)
      assert scoped.booking_branches == %{}

      hidden_path =
        FinanceNavigation.path(o, kind, s.branch.id, %{
          "detail" => id,
          "tab" => "history",
          "history_page" => "2"
        })

      {:ok, limited, _} = live(limited_conn, hidden_path)
      assert has_element?(limited, "#finance-history-rows", "Объект недоступен.")
      refute has_element?(limited, "#finance-history-rows .work-history li a")

      assert {:error, _} = mod.history_page(account().id, o, id, 1)
      path = FinanceNavigation.path(o, kind, s.branch.id, %{"detail" => id, "tab" => "history"})
      {:ok, view, _} = live(conn, path)
      render_click(element(view, "#finance-history-rows-pages-next"))
      url = assert_patch(view)
      assert url =~ "history_page=2"
      {:ok, direct, _} = live(conn, url)
      assert has_element?(direct, "#finance-history-rows-pages-pagination [aria-current]", "2")

      for entry <- second do
        assert has_element?(
                 direct,
                 "#benefit-event-#{entry.id}",
                 if(kind == :passes, do: "0", else: "0 ₽")
               )
      end

      assert {:error, {:live_redirect, %{to: visit_url}}} =
               render_click(element(direct, "#finance-history-rows ol > li:first-child a"))

      assert {:ok, drawer, _} = live(conn, visit_url)
      assert has_element?(drawer, "#visit-sheet.schedule-record-drawer .detail-tabs")
      assert has_element?(drawer, "#visit-sheet .ritmica-dialog-close[href='#{url}']")
      {:ok, direct, _} = live(conn, url)
      render_click(element(direct, "#finance-history-rows-pages-prev"))
      assert has_element?(direct, "#finance-history-rows-pages-pagination [aria-current]", "1")
    end
  end

  test "note authors and inherited session spaces are batched, duplicate mutations do not append" do
    s = studio("batches")
    a = s.owner.id
    org = s.org.id
    target = {:customer, s.customer.id}
    {:ok, initial} = Notes.create_once(a, org, target, "Entry", "once")
    assert {:ok, ^initial} = Notes.create_once(a, org, target, "Entry", "once")

    {{:ok, %{rows: [_]}}, _, single} =
      QueryProbe.capture(fn -> Notes.page(a, org, target, nil) end)

    admin = account("Second author")
    grant(s.owner, s.org, admin, :admin, [s.branch])

    for i <- 1..24 do
      {:ok, _} =
        Notes.create_once(
          if(rem(i, 2) == 0, do: a, else: admin.id),
          org,
          target,
          "Entry",
          "batch-#{i}"
        )
    end

    {{:ok, %{rows: rows, more?: true}}, _, many} =
      QueryProbe.capture(fn -> Notes.page(a, org, target, nil) end)

    assert Enum.uniq(Enum.map(rows, & &1.author)) |> Enum.sort() == ["Owner", "Second author"]

    assert Enum.frequencies_by(single, &QueryProbe.source/1) ==
             Enum.frequencies_by(many, &QueryProbe.source/1)

    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:group_classes])
    trainer = performer(s)
    shift(s, trainer)
    %{sessions: sessions} = series(s, trainer, for(h <- 9..14, do: moment(s, Time.new!(h, 0, 0))))
    inherited = Enum.map(sessions, &%{organization_id: org, session_id: &1.id, space_id: nil})

    for list <- [Enum.take(inherited, 1), inherited] do
      {decorated, _, qs} =
        QueryProbe.capture(fn -> Ritmica.Spaces.Availability.decorate(list) end)

      assert Enum.all?(decorated, & &1.space)
      assert Enum.map(qs, &QueryProbe.source/1) == ["class_sessions", "branch_spaces"]
    end

    revision = Repo.revision(Repo.reload!(s.service))

    save = fn ->
      Ritmica.Catalog.update_service(
        a,
        org,
        s.service.id,
        %{name: "Revision"},
        revision
      )
    end

    assert {:ok, updated} = save.()
    assert {:error, :stale_editor} = save.()
    assert Repo.reload!(updated).updated_at == updated.updated_at
  end

  test "search replaces the options once, retains the selected client and leaves history lazy" do
    s = studio("search-options")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:payments, :passes_and_gift_cards])
    {:ok, pass} = Passes.issue(a, o, "pass", s.customer.id, %{visits: 1})
    {:ok, _} = Customers.create(a, o, b, %{name: "Match"})
    conn = staff_conn(s.owner, "search-options@example.test")
    path = FinanceNavigation.path(o, :passes, b, %{"customer" => s.customer.id})
    {:ok, v, _} = live(conn, path)

    for q <- ["Match", "Absent", "Match"] do
      {_, _, qs} =
        QueryProbe.capture(fn ->
          render_change(element(v, "#finance-client-search"), %{"q" => q})
        end)

      assert [query] = Enum.filter(qs, &(&1.sql =~ "strpos(lower"))
      assert q in query.params

      refute Enum.any?(
               qs,
               &(QueryProbe.source(&1) in ~w(visit_passes benefit_types payment_stores pass_entries))
             )

      assert has_element?(v, "#finance-benefit-filters", "Client")
      assert has_element?(v, "#finance-benefit-filters", "Match") == (q == "Match")
    end

    detail = path <> "&detail=#{pass.id}"
    {_, _, info} = QueryProbe.capture(fn -> render_patch(v, detail) end)
    refute Enum.any?(info, &(QueryProbe.source(&1) == "pass_entries"))
    {_, _, history} = QueryProbe.capture(fn -> render_patch(v, detail <> "&tab=history") end)
    assert Enum.count(history, &(QueryProbe.source(&1) == "pass_entries")) == 1
    refute Enum.any?(history, &(&1.sql =~ "strpos(lower"))
    assert has_element?(v, "#finance-sheet .work-history")
    refute Enum.any?(info ++ history, &String.contains?(&1.sql, "FOR NO KEY UPDATE"))
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [])
    refute has_element?(v, "#finance-sheet")
    refute has_element?(v, "#finance-benefit-filters")
    assert {:error, :block_disabled} = Ritmica.Payments.BenefitCard.get(a, o, b, :pass, pass.id)
    assert {:ok, %{entries: [_]}} = Passes.history(a, o, pass.id)
  end

  test "one session lookup per retry and expired tabs lose access without a broadcast" do
    s = studio("session-retry")
    conn = staff_conn(s.owner, "retry-owner@example.test")

    views =
      for path <- [
            OperationsNavigation.path(s.org.id, :clients, s.branch.id),
            RitmicaWeb.StudioNavigation.path(s.org.id, "services", s.branch.id)
          ] do
        {:ok, v, _} = live(conn, path)
        {_, _, qs} = QueryProbe.capture(fn -> render_click(v, "retry", %{}) end, v.pid)

        assert Enum.count(
                 qs,
                 &(QueryProbe.source(&1) == "workplace_sessions" and "staff" in &1.params)
               ) == 1

        v
      end

    card =
      OperationsNavigation.path(s.org.id, :clients, s.branch.id, %{
        "client" => s.customer.id,
        "tab" => "edit"
      })

    {:ok, editor, _} = live(conn, card)
    form = element(editor, "#customer-editor")
    assert has_element?(form)

    Repo.update_all(from(w in Ritmica.Workplace.Session, where: w.account_id == ^s.owner.id),
      set: [expires_at: DateTime.add(DateTime.utc_now(), -60)]
    )

    assert {:error, {:redirect, %{to: "/panel/sign-in"}}} =
             render_submit(form, %{"name" => "Denied"})

    assert {:ok, client} = Customers.get(s.owner.id, s.org.id, s.customer.id)
    assert client.name == s.customer.name

    for v <- views do
      assert {:error, {:redirect, %{to: "/panel/sign-in"}}} = render_click(v, "retry", %{})
    end
  end

  test "direct customer links recheck scope, preserve list across tabs and invalidate on save" do
    s = studio("cached-card")
    actor = account()
    grant(s.owner, s.org, actor, :admin, [s.branch], view_contacts: true)
    conn = staff_conn(actor, "cached-card@example.test")

    card =
      OperationsNavigation.path(s.org.id, :clients, s.branch.id, %{
        "q" => "Client",
        "client" => s.customer.id
      })

    {:ok, v, _} = live(conn, card)
    row = "#client-#{s.customer.id}"
    assert has_element?(v, row)

    for tab <- ~w(notes contacts visits) do
      {_, _, qs} = QueryProbe.capture(fn -> render_patch(v, card <> "&tab=#{tab}") end)
      refute Enum.any?(qs, &(&1.sql =~ "strpos(lower" or QueryProbe.source(&1) == "performers"))
      assert has_element?(v, row)
    end

    render_patch(v, card <> "&tab=edit")
    render_submit(element(v, "#customer-editor"), %{"name" => "Changed"})
    assert has_element?(v, "#customer-card", "Changed")
    refute has_element?(v, row)
    render_patch(v, card <> "&q=Changed")
    assert has_element?(v, row, "Changed")
    {:ok, _} = Ritmica.Identity.revoke_member(s.owner.id, s.org.id, actor.id)
    assert_redirect(v, "/panel/sign-in")
    assert {:error, {_, %{to: "/panel/sign-in"}}} = live(conn, card)
  end

  @tag timeout: 600_000
  test "repeatable schedule, customer and benefit paths" do
    bench = System.get_env("RITMICA_BENCH")
    assert Repo.config()[:database] == "ritmica_test"

    for n <- if(bench, do: [100, 10_000], else: [100]) do
      {us, s} = :timer.tc(fn -> fixture(n) end)

      for i <- 1..if(bench, do: 32, else: 1) do
        run(s, i)
      end

      QueryProbe.save(n, us / 1000)
    end
  end

  defp fixture(n) do
    small = studio("small-#{n}")
    other = studio("outside-#{n}")
    s = studio("network-#{n}")
    a = s.owner.id
    org = s.org.id
    b = s.branch.id
    east = add_branch(s)
    closed = add_branch(s, "Closed")
    admin = account()
    grant(s.owner, s.org, admin, :admin, [s.branch, east])
    assert {:error, _} = Customers.get(admin.id, other.org.id, other.customer.id)
    assert {:error, _} = Customers.get(admin.id, small.org.id, small.customer.id)
    assert {:ok, _} = Customers.local_link(s.customer, east.id)
    {:ok, hidden} = Customers.create(a, org, closed.id, %{name: "Hidden"})
    assert {:error, _} = Customers.get(admin.id, org, hidden.id)

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, org, [
        :group_classes,
        :payments,
        :passes_and_gift_cards
      ])

    {:ok, pass} = Passes.issue(a, org, "pass", s.customer.id, %{visits: 5})
    now = DateTime.utc_now()

    ids =
      2..n
      |> Enum.chunk_every(500)
      |> Enum.flat_map(fn chunk ->
        rows =
          for i <- chunk,
              do: %{
                organization_id: org,
                branch_id: b,
                name: "Member #{i}",
                inserted_at: now,
                updated_at: now
              }

        {_, clients} = Repo.insert_all(Customers.Customer, rows, returning: [:id])

        passes =
          for c <- clients,
              do: %{
                organization_id: org,
                customer_id: c.id,
                actor_id: a,
                total: 1,
                available: 1,
                late_restore: false,
                no_show_restore: false,
                inserted_at: now,
                updated_at: now
              }

        {_, issued} = Repo.insert_all(Pass, passes, returning: [:id])

        entries =
          for p <- issued,
              do: %{
                organization_id: org,
                pass_id: p.id,
                actor_id: a,
                delta: 1,
                operation: "issue",
                inserted_at: now,
                updated_at: now
              }

        Repo.insert_all(Ritmica.Payments.PassEntry, entries)
        Enum.map(clients, & &1.id)
      end)

    for i <- 1..45 do
      {:ok, _} = Notes.create_customer_note(a, org, s.customer.id, "Fixture", "bench-#{i}")
    end

    Repo.update_all(from(note in Notes.Note, where: note.organization_id == ^org),
      set: [inserted_at: now]
    )

    trainer = performer(s)
    shift(s, trainer)

    %{series: series, sessions: [one, many]} =
      series(s, trainer, [moment(s, ~T[10:00:00]), moment(s, ~T[12:00:00])], 12)

    for {session, clients} <- [
          {one, [s.customer.id]},
          {many, [s.customer.id | Enum.take(ids, 11)]}
        ],
        customer <- clients do
      {:ok, [_]} =
        Bookings.book(a, org, "#{session.id}-#{customer}", customer, [
          %{branch_id: b, session_id: session.id}
        ])
    end

    if System.get_env("RITMICA_BENCH"),
      do: Repo.query!("ANALYZE customers, visit_passes, pass_entries, bookings, notes")

    conn = staff_conn(s.owner, "perf-#{n}@example.test")
    Map.merge(s, %{one: one, many: many, series: series, pass: pass, conn: conn, n: n})
  end

  defp run(s, i) do
    org = s.org.id
    b = s.branch.id
    id = s.customer.id
    clients = OperationsNavigation.path(org, :clients, b)
    card = clients <> "&client=#{id}"
    conn = QueryProbe.measure(:http, fn -> get(s.conn, clients) end)
    {:ok, v, _} = QueryProbe.measure(:connect, fn -> live(conn) end)
    QueryProbe.measure(:customer, fn -> render_patch(v, card) end)
    QueryProbe.measure(:notes, fn -> render_patch(v, card <> "&tab=notes") end)
    assert has_element?(v, "#customer-note")

    QueryProbe.measure(:note_save, fn ->
      render_submit(element(v, "#customer-note"), %{"body" => "Saved #{i}"})
    end)

    assert has_element?(v, "#customer-card article", "Saved #{i}")
    QueryProbe.measure(:visits, fn -> render_patch(v, card <> "&tab=visits") end)
    QueryProbe.measure(:contacts, fn -> render_patch(v, card <> "&tab=contacts") end)
    stop(v)

    passes = FinanceNavigation.path(org, :passes, b)
    fconn = QueryProbe.measure(:passes_http, fn -> get(s.conn, passes) end)
    {:ok, f, _} = QueryProbe.measure(:passes_connect, fn -> live(fconn) end)

    {_, time, qs} =
      QueryProbe.capture(fn ->
        render_change(element(f, "#finance-client-search"), %{"q" => "Client"})
      end)

    QueryProbe.record(:search, time, qs)
    if i == 1, do: QueryProbe.plans("search-#{s.n}", qs)

    QueryProbe.measure(:filter, fn ->
      render_submit(element(f, "#finance-benefit-filters"), %{"customer" => "#{id}"})
    end)

    path = assert_patch(f)
    assert path =~ "customer=#{id}"
    detail = path <> "&detail=#{s.pass.id}"
    QueryProbe.measure(:detail, fn -> render_patch(f, detail) end)
    QueryProbe.measure(:history, fn -> render_patch(f, detail <> "&tab=history") end)
    assert has_element?(f, "#finance-row-#{s.pass.id}")
    stop(f)

    groups = "/panel/companies/#{org}/locations/#{b}/groups?day=#{s.day}"
    {:ok, g, _} = live(s.conn, groups)
    QueryProbe.measure(:series, fn -> render_patch(g, groups <> "&series=#{s.series.id}") end)

    QueryProbe.measure(:sort, fn ->
      render_change(element(g, "#series-date-rows form"), %{"sort" => "latest"})
    end)

    queries =
      for {key, session} <- [one: s.one, many: s.many] do
        assert_patch(g)

        {_, time, qs} =
          QueryProbe.capture(fn -> render_click(element(g, "#group-session-#{session.id}")) end)

        path = assert_patch(g)
        assert path =~ "record=#{session.id}"
        QueryProbe.record(key, time, qs)
        if i == 1 and key == :many, do: QueryProbe.plans("session-#{s.n}", qs)
        assert has_element?(g, "#schedule-session-drawer")

        if key == :many do
          QueryProbe.measure(:participant, fn ->
            render_click(element(g, ".schedule-person-name a", "Client"))
          end)

          assert_patch(g)
          assert has_element?(g, "#customer-card", "Client")

          QueryProbe.measure(:return_session, fn ->
            render_click(element(g, "#customer-card a[aria-label='Назад к занятию']"))
          end)

          returned = assert_patch(g)

          assert URI.decode_query(URI.parse(returned).query) ==
                   URI.decode_query(URI.parse(path).query)

          assert has_element?(g, "#schedule-session-drawer")
          refute has_element?(g, "#customer-card")
        else
          render_patch(g, groups <> "&series=#{s.series.id}")
        end

        qs
      end

    [one, many] = queries

    assert Enum.frequencies_by(one, &QueryProbe.source/1) ==
             Enum.frequencies_by(many, &QueryProbe.source/1)

    refute Enum.any?(many, &(QueryProbe.source(&1) == "audit_events"))
    if Process.alive?(g.pid), do: stop(g)

    {:ok, editor, _} =
      live(s.conn, "/panel/companies/#{org}/network/services?service=#{s.service.id}")

    name = "Service #{i}"

    QueryProbe.measure(:service_save, fn ->
      render_submit(form(editor, "#editor-service-#{s.service.id}", %{name: name}))
      render(editor)
    end)

    assert Repo.reload!(s.service).name == name
    stop(editor)
  end

  defp stop(view), do: GenServer.stop(view.pid, :normal)
end

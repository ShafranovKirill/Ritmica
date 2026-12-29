defmodule Ritmica.NetworkRecordsTest do
  use Ritmica.DataCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.{
    Access,
    Bookings,
    Customers,
    DataExchange,
    Identity,
    NetworkRecords,
    Notes,
    Organizations
  }

  alias Ritmica.Scheduling.{Calendar, Journal}
  alias RitmicaWeb.{NetworkWorkspace, OperationsNavigation}

  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  test "A11: equal visit times paginate by ID, source cards open and the return restores filters" do
    s = studio("network-records")
    org = s.org.id
    owner = s.owner.id
    second = add_branch(s, "East")
    east = %{s | branch: second}
    trainer = performer(s)
    offer(s, trainer, second)
    shift(s, trainer, %{starts_at: ~T[00:00:00]}, second)
    shift(s, trainer)
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:group_classes])

    {:ok, east_customer} =
      Customers.create(owner, org, second.id, %{name: s.customer.name, phone: "+79991234568"})

    starts_at = moment(east, ~T[00:30:00])
    assert DateTime.to_date(starts_at) == Date.add(s.day, -1)

    {:ok, [east_visit]} =
      Bookings.book(owner, org, "east", east_customer.id, [selection(east, starts_at, trainer)])

    %{sessions: [group]} = series(s, trainer, [moment(s, ~T[12:00:00])], 25)

    group_ids =
      for n <- 1..25 do
        {:ok, customer} =
          Customers.create(owner, org, s.branch.id, %{name: "Group #{n}"})

        {:ok, [id]} =
          Bookings.book(owner, org, "group-#{n}", customer.id, [
            %{branch_id: s.branch.id, session_id: group.id}
          ])

        id
      end

    {:ok, [space]} = Ritmica.Spaces.list_spaces(owner, org, second.id)

    Repo.get!(Ritmica.Scheduling.Booking, east_visit)
    |> Ecto.Changeset.change(space_id: space.id)
    |> Repo.update!()

    space
    |> Ecto.Changeset.change(name: "Архивный кабинет", archived_at: DateTime.utc_now())
    |> Repo.update!()

    date = Date.to_iso8601(s.day)
    filters = %{"starts_on" => date, "ends_on" => date, "status" => "confirmed"}
    list = NetworkWorkspace.path(org, :records, s.branch.id, filters)
    conn = staff_conn(s.owner, "network-record-owner@example.test")

    {:ok, network, _} = live(conn, NetworkWorkspace.path(org, :branches, s.branch.id))

    {:ok, view, _} =
      network
      |> element(~s(#work-sidebar-nav [aria-label="Компания"] a), "Реестр записей")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(view, "header h1", "Реестр записей")
    render_submit(form(view, "#network-register-filters", filters))
    assert_patch(view, list)
    assert has_element?(view, "#network-register-count", "26")
    assert {:ok, %{rows: rows}} = NetworkRecords.list(owner, org, :records, filters)
    assert Enum.map(rows, & &1.id) == Enum.reverse(group_ids) ++ [east_visit]
    sorted = Map.merge(filters, %{"sort" => "oldest", "size" => "10"})

    assert {:ok, %{rows: first, total: 26, pages: 3}} =
             NetworkRecords.list(owner, org, :records, sorted)

    assert Enum.map(first, & &1.id) == [east_visit | Enum.take(group_ids, 9)]

    assert {:ok, %{rows: second_page}} =
             NetworkRecords.list(owner, org, :records, Map.put(sorted, "page", "2"))

    assert Enum.map(second_page, & &1.id) == Enum.slice(group_ids, 9, 10)

    combined =
      Map.merge(sorted, %{"service" => hd(first).service, "location" => to_string(second.id)})

    assert {:ok, %{rows: [%{id: ^east_visit}]}} =
             NetworkRecords.list(owner, org, :records, combined)

    assert {:error, :invalid_filters} =
             NetworkRecords.list(owner, org, :records, Map.put(sorted, "sort", "unknown"))

    assert has_element?(view, "#network-records-#{east_visit}")
    refute has_element?(view, "#network-register-pagination")
    filters = Map.put(filters, "size", "25")
    render_patch(view, NetworkWorkspace.path(org, :records, s.branch.id, filters))
    refute has_element?(view, "#network-records-#{east_visit}")

    page_two = NetworkWorkspace.path(org, :records, s.branch.id, Map.put(filters, "page", 2))
    view |> element("#network-register-next") |> render_click()
    assert_patch(view, page_two)
    assert has_element?(view, "#network-records-#{east_visit}", "East · Архивный кабинет")

    assert {:ok, %{bytes: bytes}} = NetworkRecords.export(owner, org, :records, combined)
    assert {:ok, book} = XlsxReader.open(bytes, source: :binary)
    assert {:ok, [header, row]} = XlsxReader.sheet(book, "Ritmica")
    assert List.last(header) == "Пространство"
    assert List.last(row) == "Архивный кабинет"

    assert has_element?(view, "#network-records-#{east_visit}", "00:30")
    refute has_element?(view, "#network-records-#{List.last(group_ids)}")

    {:ok, customer_view, _} = live(conn, page_two)

    {:ok, card, _} =
      customer_view
      |> element("#network-records-#{east_visit} .network-register-customer a")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(card, "#customer-card")
    assert has_element?(card, "#customer-card .ops-items li", "East · Архивный кабинет")
    assert has_element?(card, ~s(#customer-card a[href*="client=#{east_customer.id}"]))
    assert has_element?(card, ~s(a[href="#{page_two}"]), "К записям компании")

    {:ok, visit, _} =
      view
      |> element("#network-records-#{east_visit} a", "К записи")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(visit, "#visit-sheet", east_customer.name)
    assert has_element?(visit, "#visit-sheet", second.name)
    assert has_element?(visit, ~s(a[href="#{page_two}"]), "К записям компании")

    {:ok, returned, _} =
      visit |> element("a", "К записям компании") |> render_click() |> follow_redirect(conn)

    assert has_element?(returned, "#network-records-#{east_visit}")
    assert has_element?(returned, ~s(input[name="starts_on"][value="#{date}"]))
    assert has_element?(returned, "#network-register-prev")

    assert {:ok, %{total: 1}} =
             NetworkRecords.list(
               owner,
               org,
               :records,
               Map.put(filters, "location", to_string(second.id))
             )

    assert {:ok, %{total: 0}} =
             NetworkRecords.list(owner, org, :records, Map.put(filters, "status", "cancelled"))

    assert Calendar.local_date(starts_at, second) == s.day
  end

  test "A12: namesakes remain separate and customer, search and export respect grants" do
    s = studio("network-customers")
    org = s.org.id
    owner = s.owner.id
    second = add_branch(s, "East")
    other = business(s.operator, "foreign-customers", s.owner)
    admin = account("Limited administrator")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    practitioner = account("Practitioner")
    grant(s.owner, s.org, practitioner, :performer, [s.branch], view_contacts: true)

    {:ok, east} =
      Customers.create(owner, org, second.id, %{name: s.customer.name, phone: "+79991234568"})

    {:ok, _} =
      Notes.create_customer_note(owner, org, east.id, "Private East note", "private-note")

    {:ok, foreign} =
      Customers.create(owner, other.org.id, other.branch.id, %{
        name: s.customer.name,
        phone: s.customer.phone
      })

    assert {:ok, %{total: 1, rows: [match]}} =
             NetworkRecords.list(owner, org, :customers, %{"customer_phone" => s.customer.phone})

    assert match.id == s.customer.id
    filters = %{"customer_name" => s.customer.name}
    list = NetworkWorkspace.path(org, :customers, s.branch.id, filters)
    conn = staff_conn(s.owner, "network-customers-owner@example.test")
    {:ok, customers, _} = live(conn, list)
    refute has_element?(customers, "#network-register-count")
    assert has_element?(customers, "#network-customers-#{s.customer.id}", "Main")
    assert has_element?(customers, "#network-customers-#{east.id}", "East")
    refute has_element?(customers, "#network-customers-#{foreign.id}")

    {:ok, legacy, _} = live(conn, NetworkWorkspace.path(org, :customers, nil, filters))
    assert has_element?(legacy, "#network-register-results tbody tr:nth-child(2):last-child")
    assert has_element?(legacy, "#workplace-sidebar[data-workspace-branch='#{s.branch.id}']")
    assert has_element?(legacy, "#work-sidebar-nav a[href$='/locations/#{s.branch.id}/journal']")
    customers_path = NetworkWorkspace.path(org, :customers, s.branch.id)
    assert has_element?(legacy, "#work-sidebar-nav a[href='#{customers_path}']")

    {:ok, from_east, _} = live(conn, NetworkWorkspace.path(org, :customers, second.id, filters))
    assert has_element?(from_east, "#network-register-results tbody tr:nth-child(2):last-child")
    assert has_element?(from_east, "#workplace-sidebar[data-workspace-branch='#{second.id}']")

    assert has_element?(customers, "#network-customers-more-menu #network-register-export")
    render_click(element(customers, "#client-open-#{east.id}"))
    assert has_element?(customers, "#customer-card")
    assert has_element?(customers, "#network-register-results")
    assert has_element?(customers, "#workplace-sidebar[data-workspace-branch='#{s.branch.id}']")
    refute has_element?(customers, "#operations-screen")

    customers |> element("#customer-card a", "Контакты и согласия") |> render_click()
    assert has_element?(customers, "#customer-consent")
    render_click(element(customers, "#customer-card a", "К клиентам компании"))
    refute has_element?(customers, "#customer-card")
    assert has_element?(customers, ~s(input[name="customer_name"][value="#{s.customer.name}"]))
    render_click(element(customers, "#client-name-#{east.id}"))
    assert has_element?(customers, "#customer-card")
    render_click(element(customers, "#customer-edit"))
    assert has_element?(customers, "#network-register-results")
    render_submit(element(customers, "#customer-editor"), %{"name" => east.name})
    assert has_element?(customers, "#customer-card")
    refute has_element?(customers, "#customer-edit-dialog")

    export = "/panel/companies/#{org}/network/customers/export?" <> URI.encode_query(filters)
    bytes = conn |> get(export) |> response(200)
    assert {:ok, workbook} = XlsxReader.open(bytes, source: :binary)
    assert {:ok, [header | rows]} = XlsxReader.sheet(workbook, "Ritmica", type_conversion: false)
    assert header == ~w(customer_id branch_id branch customer phone)
    assert Enum.map(rows, &Enum.at(&1, 0)) == Enum.map([east.id, s.customer.id], &to_string/1)
    assert Enum.map(rows, &Enum.at(&1, 4)) == [east.phone, s.customer.phone]

    assert {:ok, foreign_filter, _} =
             live(
               conn,
               NetworkWorkspace.path(
                 org,
                 :customers,
                 nil,
                 Map.put(filters, "location", other.branch.id)
               )
             )

    refute has_element?(foreign_filter, "#network-register-results")

    limited_admin = staff_conn(admin, "limited-network-admin@example.test")
    limited_practitioner = staff_conn(practitioner, "limited-practitioner@example.test")

    for limited <- [limited_admin, limited_practitioner] do
      assert {:ok, denied, html} = live(limited, list)
      refute html =~ s.customer.phone
      refute has_element?(denied, "#network-register-results")
      refute has_element?(denied, "#network-register-export")
      refute render_submit(denied, "filter", filters) =~ s.customer.phone
      assert limited |> get(export) |> response(404)

      direct = OperationsNavigation.path(org, :clients, second.id, %{"client" => east.id})
      assert {:ok, _, html} = live(limited, direct)
      refute html =~ "Private East note"
      refute html =~ east.phone
      refute html =~ s.customer.phone
    end

    assert {:ok, true} = Access.run(practitioner.id, org, :member, &{:ok, Access.contacts?(&1)})

    for user <- [admin, practitioner] do
      assert {:error, :forbidden} =
               DataExchange.prepare_export(user.id, org, s.branch.id, :customers)
    end

    assert {:error, :forbidden} = Customers.search_phone(admin.id, org, s.customer.phone)

    owner_card =
      OperationsNavigation.path(org, :clients, s.branch.id, %{"client" => s.customer.id})

    assert {:ok, local, local_html} = live(limited_admin, owner_card)
    assert has_element?(local, "#customer-card")
    refute local_html =~ s.customer.phone
    refute has_element?(local, "#customer-card a", "Контакты и согласия")

    backup = account("Backup owner")
    grant(s.operator, s.org, backup, :owner)
    assert {:ok, customers, _} = live(conn, list)
    assert {:ok, _} = Identity.revoke_member(backup.id, org, owner)
    refute has_element?(customers, "#network-register-results")
    assert conn |> get(export) |> response(404)

    assert {:ok, other_view, _} =
             live(conn, NetworkWorkspace.path(other.org.id, :customers, nil, filters))

    assert has_element?(other_view, "#network-customers-#{foreign.id}:only-child")
    refute render(other_view) =~ "East"
  end

  test "A13: network history separates relatives within one organization and preserves source records" do
    s = studio("network-history")
    foreign = studio("foreign-history")
    grant(s.operator, foreign.org, s.owner, :owner)
    east = %{s | branch: add_branch(s, "East")}
    org = s.org.id
    owner = s.owner.id

    {:ok, relative} =
      Customers.create(owner, org, east.branch.id, %{name: "Relative", phone: "+79991234568"})

    {:ok, consent} =
      Customers.record_contact_consent(owner, org, relative.id, %{
        purpose: "marketing",
        policy_version: "1",
        granted: false
      })

    [main_id, east_id, other_id] =
      for {studio, customer} <- [{s, s.customer}, {east, relative}, {foreign, foreign.customer}] do
        trainer = performer(studio)
        shift(studio, trainer)

        {:ok, [id]} =
          Bookings.book(
            studio.owner.id,
            studio.org.id,
            "network-history-#{customer.id}",
            customer.id,
            [
              selection(studio, moment(studio, ~T[10:00:00]), trainer)
            ]
          )

        id
      end

    {:ok, [space]} = Ritmica.Spaces.list_spaces(owner, org, east.branch.id)

    Repo.get!(Ritmica.Scheduling.Booking, east_id)
    |> Ecto.Changeset.change(space_id: space.id)
    |> Repo.update!()

    refute relative.phone == s.customer.phone
    params = %{"customer" => to_string(relative.id)}

    assert {:ok, %{total: 1, rows: [%{id: ^east_id} = row]}} =
             NetworkRecords.list(owner, org, :customer_history, params)

    assert row.space == space.name

    assert {:ok, %{total: 0}} =
             NetworkRecords.list(
               owner,
               org,
               :customer_history,
               Map.put(params, "location", to_string(s.branch.id))
             )

    assert {:error, :not_found} =
             NetworkRecords.list(owner, org, :customer_history, %{
               "customer" => to_string(foreign.customer.id)
             })

    assert {:error, :not_found} =
             NetworkRecords.list(
               owner,
               org,
               :customer_history,
               Map.put(params, "location", to_string(foreign.branch.id))
             )

    conn = staff_conn(s.owner, "history-owner@example.test")
    filters = %{"customer_name" => relative.name, "location" => to_string(east.branch.id)}
    customers_path = NetworkWorkspace.path(org, :customers, s.branch.id, filters)
    {:ok, customers, _} = live(conn, customers_path)

    render_click(element(customers, "#client-open-#{relative.id}"))

    {:ok, visit, _} =
      customers
      |> element("#customer-card a", "К записи")
      |> render_click()
      |> follow_redirect(conn)

    {:ok, returned, _} =
      visit
      |> element("#visit-sheet a[aria-label='Закрыть визит']")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(returned, "#customer-card", relative.name)
    render_click(element(returned, "#customer-card a", "К клиентам компании"))
    assert_patch(returned, customers_path)

    {:ok, history, _} =
      returned
      |> element("#network-customers-#{relative.id} a", "История клиента")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(
             history,
             ~s(#work-sidebar-nav .is-active [aria-label="Компания"] .work-nav-children a[aria-current=page]),
             "Клиенты"
           )

    assert has_element?(history, ~s(#work-sidebar-nav [aria-label="Компания"] details[open]))

    refute has_element?(history, "#network-customer_history-#{main_id}")
    assert has_element?(history, "#network-customer_history-#{east_id}", "East")
    refute has_element?(history, "#network-customer_history-#{other_id}")
    refute has_element?(history, "#network-register-export")

    day = Date.to_iso8601(s.day)
    next_day = Date.to_iso8601(Date.add(s.day, 1))

    render_submit(
      form(history, "#network-register-filters", %{"starts_on" => next_day, "ends_on" => next_day})
    )

    refute has_element?(history, "#network-customer_history-#{main_id}")
    refute has_element?(history, "#network-customer_history-#{east_id}")

    render_submit(
      form(history, "#network-register-filters", %{
        "location" => to_string(east.branch.id),
        "starts_on" => day,
        "ends_on" => day
      })
    )

    filtered_history_path = assert_patch(history)
    refute has_element?(history, "#network-customer_history-#{main_id}")

    {:ok, visit, _} =
      history
      |> element("#network-customer_history-#{east_id} a", "К записи")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(visit, "#visit-sheet", relative.name)
    visit |> element("#visit-sheet a", "История") |> render_click()

    {:ok, returned, _} =
      visit |> element("a", "К истории клиента") |> render_click() |> follow_redirect(conn)

    refute has_element?(returned, "#network-customer_history-#{main_id}")
    assert has_element?(returned, "#network-customer_history-#{east_id}")

    assert has_element?(
             returned,
             ~s(#network-register-filters input[name=starts_on][value="#{day}"])
           )

    assert has_element?(
             returned,
             ~s(#network-register-filters input[name=ends_on][value="#{day}"])
           )

    returned |> element("a", "Сбросить") |> render_click()
    assert_patch(returned)
    assert has_element?(returned, "#network-register-period [data-period-value]", "Сегодня")
    refute has_element?(returned, "#network-customer_history-#{main_id}")

    {:ok, back_to_customers, _} =
      returned
      |> element("a", "К клиентам компании")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(back_to_customers, "#network-customers-#{relative.id}")

    assert has_element?(
             back_to_customers,
             ~s(input[name="customer_name"][value="#{relative.name}"])
           )

    refute has_element?(back_to_customers, "#network-customers-#{s.customer.id}")

    admin = account("Limited history administrator")
    grant(s.owner, s.org, admin, :admin, [east.branch], view_contacts: true)
    limited = staff_conn(admin, "limited-history@example.test")
    assert {:error, :forbidden} = NetworkRecords.list(admin.id, org, :customer_history, params)
    {:ok, denied, html} = live(limited, filtered_history_path)
    refute html =~ relative.name
    refute html =~ relative.phone
    refute has_element?(denied, "#network-register-count")

    assert {:ok, [%{id: ^main_id}]} = Journal.customer_history(owner, org, s.customer.id)
    assert {:ok, [%{id: ^east_id}]} = Journal.customer_history(owner, org, relative.id)
    assert {:ok, ^relative} = Customers.get(owner, org, relative.id)
    assert {:ok, [^consent]} = Customers.list_consents(owner, org, relative.id)

    {:ok, open_history, _} = live(conn, filtered_history_path)
    backup = account("Backup history owner")
    grant(s.operator, s.org, backup, :owner)
    assert {:ok, _} = Identity.revoke_member(backup.id, org, owner)
    refute has_element?(open_history, "#network-register-results")
  end
end

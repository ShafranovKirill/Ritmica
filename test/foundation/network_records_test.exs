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

  alias Ritmica.Scheduling.Calendar
  alias RitmicaWeb.{NetworkWorkspace, OperationsLive}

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
      Customers.create(owner, org, second.id, %{name: s.customer.name, phone: s.customer.phone})

    starts_at = moment(east, ~T[00:30:00])
    assert DateTime.to_date(starts_at) == Date.add(s.day, -1)

    {:ok, [east_visit]} =
      Bookings.book(owner, org, "east", east_customer.id, [selection(east, starts_at, trainer)])

    %{sessions: [group]} = series(s, trainer, [moment(s, ~T[12:00:00])], 25)

    group_ids =
      for n <- 1..25 do
        {:ok, customer} =
          Customers.create(owner, org, s.branch.id, %{name: "Group #{n}", phone: s.customer.phone})

        {:ok, [id]} =
          Bookings.book(owner, org, "group-#{n}", customer.id, [
            %{branch_id: s.branch.id, session_id: group.id}
          ])

        id
      end

    date = Date.to_iso8601(s.day)
    filters = %{"starts_on" => date, "ends_on" => date, "status" => "confirmed"}
    list = NetworkWorkspace.path(org, :records, s.branch.id, filters)
    conn = staff_conn(s.owner, "network-record-owner@example.test")

    {:ok, network, _} = live(conn, NetworkWorkspace.path(org, :branches, s.branch.id))

    {:ok, view, _} =
      network
      |> element("#work-sidebar-nav a", "Записи")
      |> render_click()
      |> follow_redirect(conn)

    render_submit(form(view, "#network-register-filters", filters))
    assert_patch(view, list)
    assert has_element?(view, "#network-register-count", "26")
    assert {:ok, %{rows: rows}} = NetworkRecords.list(owner, org, :records, filters)
    assert Enum.map(rows, & &1.id) == Enum.reverse(group_ids)
    refute has_element?(view, "#network-records-#{east_visit}")

    page_two = NetworkWorkspace.path(org, :records, s.branch.id, Map.put(filters, "page", 2))
    view |> element("#network-register-next") |> render_click()
    assert_patch(view, page_two)
    assert has_element?(view, "#network-records-#{east_visit}", "East")
    assert has_element?(view, "#network-records-#{east_visit}", "00:30")
    refute has_element?(view, "#network-records-#{List.last(group_ids)}")

    {:ok, visit, _} =
      view
      |> element("#network-records-#{east_visit} a")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(visit, "#visit-sheet", east_customer.name)
    assert has_element?(visit, "#visit-sheet", second.name)
    assert has_element?(visit, ~s(a[href="#{page_two}"]), "К записям сети")

    {:ok, returned, _} =
      visit |> element("a", "К записям сети") |> render_click() |> follow_redirect(conn)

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

  test "A12: identical contacts remain source rows and customer, search and export respect grants" do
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
      Customers.create(owner, org, second.id, %{name: s.customer.name, phone: s.customer.phone})

    {:ok, _} =
      Notes.create_customer_note(owner, org, east.id, "Private East note", "private-note")

    {:ok, foreign} =
      Customers.create(owner, other.org.id, other.branch.id, %{
        name: "Foreign record",
        phone: s.customer.phone
      })

    filters = %{"customer_phone" => s.customer.phone}
    list = NetworkWorkspace.path(org, :customers, s.branch.id, filters)
    conn = staff_conn(s.owner, "network-customers-owner@example.test")
    {:ok, customers, _} = live(conn, list)
    assert has_element?(customers, "#network-register-count", "2")
    assert has_element?(customers, "#network-customers-#{s.customer.id}", "Main")
    assert has_element?(customers, "#network-customers-#{east.id}", "East")
    refute has_element?(customers, "#network-customers-#{foreign.id}")

    {:ok, card, _} =
      customers
      |> element("#network-customers-#{east.id} a")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(card, "#customer-card")

    assert has_element?(
             card,
             ~s(#customer-card a[href*="branch=#{second.id}"]),
             "Контакты и согласия"
           )

    card |> element("#customer-card a", "Контакты и согласия") |> render_click()
    assert has_element?(card, "#customer-card a", "К клиентам сети")

    {:ok, returned, _} =
      card
      |> element("#customer-card a", "К клиентам сети")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(returned, ~s(input[name="customer_phone"][value="#{s.customer.phone}"]))

    export = "/admin/organizations/#{org}/network/customers/export?" <> URI.encode_query(filters)
    bytes = conn |> get(export) |> response(200)
    assert {:ok, workbook} = XlsxReader.open(bytes, source: :binary)
    assert {:ok, [header | rows]} = XlsxReader.sheet(workbook, "Ritmica", type_conversion: false)
    assert header == ~w(customer_id branch_id branch customer phone)
    assert Enum.map(rows, &Enum.at(&1, 0)) == Enum.map([east.id, s.customer.id], &to_string/1)
    assert Enum.map(rows, &Enum.at(&1, 4)) == [s.customer.phone, s.customer.phone]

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
      refute has_element?(denied, "#network-register-count")
      refute has_element?(denied, "#network-register-export")
      refute render_submit(denied, "filter", filters) =~ s.customer.phone
      assert limited |> get(export) |> response(404)

      direct = OperationsLive.path(org, :clients, second.id, %{"client" => east.id})
      assert {:ok, _, html} = live(limited, direct)
      refute html =~ "Private East note"
      refute html =~ s.customer.phone
    end

    assert {:ok, true} = Access.run(practitioner.id, org, :member, &{:ok, Access.contacts?(&1)})

    for user <- [admin, practitioner] do
      assert {:error, :forbidden} =
               DataExchange.prepare_export(user.id, org, s.branch.id, :customers)
    end

    assert {:error, :forbidden} = Customers.search_phone(admin.id, org, s.customer.phone)
    owner_card = OperationsLive.path(org, :clients, s.branch.id, %{"client" => s.customer.id})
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

    assert has_element?(other_view, "#network-register-count", "1")
    refute render(other_view) =~ "East"
  end
end

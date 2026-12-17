defmodule Ritmica.AdminAccessMatrixTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest, only: [live: 2]
  import Ritmica.SchedulingFixtures

  import Ritmica.WorkplaceFixtures,
    only: [capture_workplace_mail: 0, operator_visit_conn: 2, work_conn: 3]

  alias Ritmica.{
    Bookings,
    Catalog,
    ClientLogin,
    Customers,
    EmailIdentity,
    Identity,
    Mail,
    Organizations,
    Publication,
    Reports,
    Workplace
  }

  alias Ritmica.Scheduling.{Journal, Visit}

  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  defp sample(s) do
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])
    person = performer(s)
    shift(s, person)

    {:ok, customer} =
      Customers.update(s.owner.id, s.org.id, s.customer.id, %{performer_id: person.id})

    {:ok, [id]} =
      Bookings.book(s.owner.id, s.org.id, "matrix", customer.id, [
        selection(s, moment(s, ~T[10:00:00]), person)
      ])

    Map.merge(s, %{person: person, customer: customer, visit: id})
  end

  defp denied(result), do: assert(result in [{:error, :not_found}, {:error, :forbidden}])

  defp inaccessible(actor, s) do
    org = s.org.id
    branch = s.branch.id
    denied(Customers.get(actor, org, s.customer.id))
    denied(Customers.update(actor, org, s.customer.id, %{name: "Forbidden"}))
    assert_customer(s, s.customer.name)
    denied(Journal.list(actor, org, branch, s.day, :day))
    denied(Bookings.cancel(actor, org, Ecto.UUID.generate(), s.visit, "Forbidden"))
    assert_visit(s, s.visit, :confirmed)
    denied(Reports.branch(actor, org, branch, s.day, s.day))
    denied(Organizations.get_branch(actor, org, branch))
    denied(Organizations.update_branch(actor, org, branch, %{name: "Forbidden"}))
    assert_branch(s, s.branch.name)
  end

  defp assert_customer(s, name) do
    id = s.customer.id
    assert {:ok, %{id: ^id, name: ^name}} = Customers.get(s.owner.id, s.org.id, id)
  end

  defp assert_branch(s, name) do
    id = s.branch.id
    assert {:ok, %{id: ^id, name: ^name}} = Organizations.get_branch(s.owner.id, s.org.id, id)
  end

  defp assert_visit(s, id, status) do
    branch_id = s.branch.id

    assert {:ok, %{id: ^id, branch_id: ^branch_id, status: ^status}} =
             Visit.get(s.owner.id, s.org.id, id)
  end

  defp readable(actor, s) do
    assert {:ok, customer} = Customers.get(actor, s.org.id, s.customer.id)
    assert customer.id == s.customer.id
    assert {:ok, [%{booking: booking}]} = Journal.list(actor, s.org.id, s.branch.id, s.day, :day)
    assert booking.id == s.visit
    assert {:ok, branch} = Organizations.get_branch(actor, s.org.id, s.branch.id)
    assert branch.id == s.branch.id
  end

  defp manager(actor, s) do
    readable(actor, s)
    assert {:ok, report} = Reports.branch(actor, s.org.id, s.branch.id, s.day, s.day)
    assert report.branch_id == s.branch.id
    %{customer: %{id: customer}, branch: %{id: branch}, visit: visit} = s

    assert {:ok, %{id: ^customer, name: "Updated"}} =
             Customers.update(actor, s.org.id, s.customer.id, %{name: "Updated"})

    assert_customer(s, "Updated")

    assert {:ok, %{id: ^branch, name: "Updated"}} =
             Organizations.update_branch(actor, s.org.id, s.branch.id, %{name: "Updated"})

    assert_branch(s, "Updated")

    assert {:ok, [^visit]} =
             Bookings.cancel(actor, s.org.id, "matrix-cancel-#{s.visit}", s.visit, "Updated")

    assert_visit(s, visit, :cancelled)
  end

  defp working_routes(s) do
    root = "/admin/organizations/#{s.org.id}"

    [
      "#{root}/operations/clients?branch=#{s.branch.id}&client=#{s.customer.id}",
      "#{root}/branches/#{s.branch.id}/journal?day=#{s.day}",
      "#{root}/reports/branch_report?branch=#{s.branch.id}",
      "#{root}/settings/branches?branch=#{s.branch.id}"
    ]
  end

  defp signed_out_routes(conn, s) do
    for path <- working_routes(s) do
      assert redirected_to(get(conn, path)) == "/admin/sign-in"
    end

    root = "/admin/organizations/#{s.org.id}"

    for path <- [
          "#{root}/operations/clients?branch=#{s.branch.id}&client=#{s.customer.id}&tab=edit",
          "#{root}/visits/#{s.visit}",
          "#{root}/settings/branches?branch=#{s.branch.id}"
        ] do
      assert {:error, {:redirect, %{to: "/admin/sign-in"}}} = live(conn, path)
    end
  end

  defp cross_studio_routes(conn, s) do
    root = "/admin/organizations/#{s.org.id}"
    [client, journal, report, settings] = working_routes(s)

    for {path, denial} <- [
          {client, "Операция недоступна для вашей роли."},
          {client <> "&tab=edit", "Операция недоступна для вашей роли."},
          {journal, "Объект недоступен. Возможно, ваши права изменились."},
          {"#{root}/visits/#{s.visit}", "Объект недоступен. Возможно, ваши права изменились."},
          {report, "Раздел или филиал недоступен."},
          {settings, "Нет доступа к разделу или операции."}
        ] do
      html = html_response(get(conn, path), 200)
      assert html =~ denial
      refute html =~ s.customer.name
      refute html =~ s.branch.name
      assert {:ok, _view, html} = live(conn, path)
      assert html =~ denial
      refute html =~ s.customer.name
      refute html =~ s.branch.name
    end
  end

  defp public_client_session(s, address) do
    assert {:ok, _} =
             Organizations.set_blocks(s.operator.id, s.org.id, [
               :reports_and_payroll,
               :online_booking
             ])

    assert {:ok, _} = Organizations.set_catalog_public(s.operator.id, s.org.id, true)
    assert {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{"email_login" => true})
    assert {:ok, _} = publish_site(s.operator, s.owner, s.org)
    assert {:ok, %{token: anonymous}} = ClientLogin.begin(s.org.slug, %{})

    assert {:ok, %{id: challenge}} =
             EmailIdentity.request(
               s.org.slug,
               anonymous,
               %{"purpose" => "register", "email" => address},
               {127, 0, 0, 1}
             )

    delivery =
      Repo.get_by!(Mail.SystemDelivery, system_purpose: "challenge", system_key: challenge)

    assert :ok = Mail.process(delivery.id)
    assert_received {:work_mail, %{address: ^address, text: body}}
    assert [code] = Regex.run(~r/\b\d{6}\b/, body)

    assert {:ok, %{token: token, authenticated: true}} =
             EmailIdentity.confirm(s.org.slug, anonymous, %{
               "purpose" => "register",
               "id" => challenge,
               "code" => code
             })

    conn = Plug.Conn.put_req_header(build_conn(), "authorization", "Bearer " <> token)

    assert %{"data" => %{"authenticated" => true}} =
             conn |> get("/public/#{s.org.slug}/form/login") |> json_response(200)

    flow = Repo.get_by!(ClientLogin.Flow, token_hash: Ritmica.Channels.Tokens.hash(token))
    {conn, flow.account_id}
  end

  test "matching local ids never extend a platform session or a membership into another studio" do
    a = sample(provisioned_studio("matrix-one"))
    b = sample(provisioned_studio("matrix-two"))
    assert {a.branch.id, a.customer.id, a.visit} == {b.branch.id, b.customer.id, b.visit}

    assert {:ok, customer} =
             Customers.update(b.owner.id, b.org.id, b.customer.id, %{name: "B-only customer"})

    assert {:ok, branch} =
             Organizations.update_branch(b.owner.id, b.org.id, b.branch.id, %{
               name: "B-only branch"
             })

    b = %{b | customer: customer, branch: branch}
    inaccessible(a.owner.id, b)
    inaccessible(a.operator.id, b)
    inaccessible(account("Customer").id, b)
    conn = operator_visit_conn(a, "matrix-operator@example.test")

    assert {:ok, %{account_id: actor}} =
             Workplace.authenticate(Plug.Conn.get_session(conn, "workplace_staff"), "staff")

    inaccessible(actor, b)

    signed_out_routes(build_conn(), b)
    cross_studio_routes(conn, b)
    inaccessible(actor, b)

    branch_id = a.branch.id

    assert {:ok, %{id: ^branch_id, name: "Owner"}} =
             Organizations.update_branch(a.owner.id, a.org.id, a.branch.id, %{name: "Owner"})

    assert_branch(a, "Owner")
    manager(actor, a)
  end

  test "network record visibility does not grant a source visit or a mutation" do
    s = sample(studio("matrix-summary"))
    branch = add_branch(s)
    reader = account()
    grant(s.owner, s.org, reader, :admin, [branch])

    {:ok, :admin} =
      Identity.update_role(s.operator.id, s.org.id, :admin, %{"network_records" => true}, :any)

    org = s.org.id
    id = s.visit

    assert {:ok, %{rows: [%{id: ^id}]}} =
             Ritmica.NetworkRecords.list(reader.id, org, :records, %{})

    denied(Visit.get(reader.id, org, id))
    denied(Bookings.cancel(reader.id, org, "summary-cancel", id, "Forbidden"))
    assert_visit(s, id, :confirmed)
    conn = work_conn(reader, "summary-reader@example.test", "staff")
    {:ok, _, html} = live(conn, RitmicaWeb.JournalPaths.visit_path(org, id, %{}))
    refute html =~ ~s(id="visit-sheet")
    refute html =~ s.customer.phone
  end

  test "assigned branch, another branch, own customer and another performer's customer" do
    s = sample(studio("matrix-branches"))
    other = add_branch(s)

    {:ok, customer} =
      Customers.create(s.owner.id, s.org.id, other.id, %{name: "Elsewhere", phone: "+79991234568"})

    offer(s, s.person, other)
    shift(s, s.person, %{}, other)
    pick = %{selection(s, moment(s, ~T[12:00:00]), s.person) | branch_id: other.id}
    {:ok, [visit]} = Bookings.book(s.owner.id, s.org.id, "elsewhere", customer.id, [pick])
    b2 = %{s | customer: customer, branch: other, visit: visit}
    reception = account()
    grant(s.owner, s.org, reception, :reception, [s.branch])
    readable(reception.id, s)
    denied(Reports.branch(reception.id, s.org.id, s.branch.id, s.day, s.day))
    denied(Organizations.update_branch(reception.id, s.org.id, s.branch.id, %{name: "Forbidden"}))
    assert_branch(s, s.branch.name)

    customer_id = s.customer.id

    assert {:ok, %{id: ^customer_id, name: "Reception"}} =
             Customers.update(reception.id, s.org.id, s.customer.id, %{name: "Reception"})

    assert_customer(s, "Reception")
    admin = account()
    grant(s.owner, s.org, admin, :admin, [s.branch])
    own = account()
    grant(s.owner, s.org, own, :performer, [s.branch])
    {:ok, _} = Catalog.link_performer_account(s.owner.id, s.org.id, s.person.id, own.id)
    denied(Customers.update(own.id, s.org.id, s.customer.id, %{name: "Forbidden"}))
    assert_customer(s, "Reception")
    denied(Reports.branch(own.id, s.org.id, s.branch.id, s.day, s.day))
    assert {:ok, %{id: branch}} = Organizations.get_branch(own.id, s.org.id, s.branch.id)
    assert branch == s.branch.id
    denied(Organizations.update_branch(own.id, s.org.id, s.branch.id, %{name: "Forbidden"}))
    assert_branch(s, s.branch.name)

    {:ok, stranger} =
      Customers.create(s.owner.id, s.org.id, s.branch.id, %{name: "Other", phone: "+79991234569"})

    policy =
      Map.new(~w(customers edit_customer journal transition reports edit_branch), &{&1, true})

    {:ok, key} = Identity.create_role(s.operator.id, s.org.id, "Partner", :admin, policy, :any)
    custom = account()
    grant(s.owner, s.org, custom, key, [s.branch])
    for person <- [reception, admin, own, custom], do: inaccessible(person.id, b2)
    manager(custom.id, s)

    colleague = performer(s, "Colleague")
    shift(s, colleague)

    assert {:ok, [peer_visit]} =
             Bookings.book(s.owner.id, s.org.id, "peer", stranger.id, [
               selection(s, moment(s, ~T[14:00:00]), colleague)
             ])

    denied(Customers.get(own.id, s.org.id, stranger.id))
    denied(Customers.update(own.id, s.org.id, stranger.id, %{name: "Forbidden"}))
    assert_customer(%{s | customer: stranger}, stranger.name)
    denied(Journal.booking_history(own.id, s.org.id, peer_visit))
    denied(Bookings.cancel(own.id, s.org.id, "peer-cancel", peer_visit, "Forbidden"))
    assert_visit(s, peer_visit, :confirmed)

    assert {:ok, ^key} =
             Identity.update_custom_role(
               s.operator.id,
               s.org.id,
               key,
               "Partner",
               Map.new(policy, fn {k, _} -> {k, false} end),
               :any
             )

    denied(Customers.get(custom.id, s.org.id, s.customer.id))
    denied(Customers.update(custom.id, s.org.id, s.customer.id, %{name: "Forbidden"}))
    assert_customer(s, "Updated")
    denied(Journal.list(custom.id, s.org.id, s.branch.id, s.day, :day))
    denied(Bookings.cancel(custom.id, s.org.id, "custom-revoked-cancel", peer_visit, "Forbidden"))
    assert_visit(s, peer_visit, :confirmed)
    denied(Reports.branch(custom.id, s.org.id, s.branch.id, s.day, s.day))
    denied(Organizations.update_branch(custom.id, s.org.id, s.branch.id, %{name: "Forbidden"}))
    assert_branch(s, "Updated")

    assert {:ok, %{id: ^branch, name: "Updated"}} =
             Organizations.get_branch(custom.id, s.org.id, s.branch.id)
  end

  test "an own-scoped custom role keeps branch access and cannot edit own or other customers" do
    s = sample(studio("matrix-custom-own"))
    employee = account("Own-scoped employee")

    policy = %{
      "data_scope" => "own",
      "customers" => true,
      "edit_customer" => true,
      "journal" => true,
      "reports" => true,
      "edit_branch" => true
    }

    assert {:ok, key} =
             Identity.create_role(s.operator.id, s.org.id, "Инструктор", :admin, policy, :any)

    grant(s.owner, s.org, employee, key, [s.branch])

    assert {:ok, _} =
             Catalog.link_performer_account(s.owner.id, s.org.id, s.person.id, employee.id)

    readable(employee.id, s)

    assert {:ok, peer} =
             Customers.create(s.owner.id, s.org.id, s.branch.id, %{
               name: "Other",
               phone: "+79991234569"
             })

    colleague = performer(s, "Colleague")
    shift(s, colleague)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "peer", peer.id, [
               selection(s, moment(s, ~T[14:00:00]), colleague)
             ])

    denied(Customers.get(employee.id, s.org.id, peer.id))
    denied(Customers.update(employee.id, s.org.id, s.customer.id, %{name: "Forbidden"}))
    assert_customer(s, s.customer.name)
    denied(Customers.update(employee.id, s.org.id, peer.id, %{name: "Forbidden"}))
    assert_customer(%{s | customer: peer}, peer.name)
    denied(Reports.branch(employee.id, s.org.id, s.branch.id, s.day, s.day))
    denied(Organizations.update_branch(employee.id, s.org.id, s.branch.id, %{name: "Forbidden"}))
    assert_branch(s, s.branch.name)
  end

  test "each workplace role stays within its organization with matching local object ids" do
    a = sample(provisioned_studio("matrix-member-a"))
    b = sample(provisioned_studio("matrix-member-b"))
    assert {a.branch.id, a.customer.id, a.visit} == {b.branch.id, b.customer.id, b.visit}

    assert {:ok, custom} =
             Identity.create_role(
               a.operator.id,
               a.org.id,
               "Управляющий филиалом",
               :admin,
               %{},
               :any
             )

    assert {:ok, own} =
             Identity.create_role(
               a.operator.id,
               a.org.id,
               "Инструктор",
               :admin,
               %{"data_scope" => "own", "journal" => true},
               :any
             )

    inaccessible(a.owner.id, b)

    for role <- [:admin, :reception, :performer, custom, own] do
      actor = account()
      grant(a.owner, a.org, actor, role, [a.branch])

      if role in [:performer, own] do
        profile = performer(a, "Employee #{actor.id}")

        assert {:ok, _} =
                 Catalog.link_performer_account(a.owner.id, a.org.id, profile.id, actor.id)
      end

      assert {:ok, %{id: branch}} = Organizations.get_branch(actor.id, a.org.id, a.branch.id)
      assert branch == a.branch.id
      inaccessible(actor.id, b)
    end
  end

  test "an operator login alone cannot open workplace routes or mutate either studio" do
    a = sample(provisioned_studio("matrix-operator-a"))
    b = sample(provisioned_studio("matrix-operator-b"))
    conn = work_conn(a.operator, "matrix-platform@example.test", "operator")
    token = Plug.Conn.get_session(conn, "workplace_operator")
    assert {:ok, %{account_id: actor}} = Workplace.authenticate(token, "operator")
    assert actor == a.operator.id

    for s <- [a, b] do
      signed_out_routes(conn, s)
      inaccessible(actor, s)
    end
  end

  test "an operator working visit reads and changes records in both branches of its studio" do
    a = sample(provisioned_studio("matrix-operator-visit"))
    second = %{a | branch: add_branch(a)}

    assert {:ok, customer} =
             Customers.create(a.owner.id, a.org.id, second.branch.id, %{
               name: "Second client",
               phone: "+79991234568"
             })

    offer(second, a.person, second.branch)
    shift(second, a.person)

    assert {:ok, [visit]} =
             Bookings.book(a.owner.id, a.org.id, "second", customer.id, [
               selection(second, moment(second, ~T[14:00:00]), a.person)
             ])

    conn = operator_visit_conn(a, "matrix-visit@example.test")
    token = Plug.Conn.get_session(conn, "workplace_staff")
    assert {:ok, %{account_id: actor}} = Workplace.authenticate(token, "staff")
    assert {:ok, branches} = Organizations.list_branches(actor, a.org.id)
    assert Enum.sort(Enum.map(branches, & &1.id)) == Enum.sort([a.branch.id, second.branch.id])

    for s <- [a, %{second | customer: customer, visit: visit}] do
      for path <- working_routes(s), do: assert(html_response(get(conn, path), 200))
      manager(actor, s)
    end
  end

  test "a guest and a signed-in public client lack workplace routes and mutations" do
    a = sample(studio("matrix-public-a"))
    b = sample(studio("matrix-public-b"))
    {client, actor} = public_client_session(a, "matrix-client@example.test")

    for s <- [a, b] do
      signed_out_routes(build_conn(), s)
      signed_out_routes(client, s)
      inaccessible(actor, s)
    end
  end
end

defmodule Ritmica.AdminAccessMatrixTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, operator_visit_conn: 2]
  alias Ritmica.{Bookings, Catalog, Customers, Identity, Organizations, Reports, Workplace}
  alias Ritmica.Scheduling.Journal

  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  defp sample(s) do
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])
    person = performer(s)
    shift(s, person)

    {:ok, [id]} =
      Bookings.book(s.owner.id, s.org.id, "matrix", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), person)
      ])

    Map.merge(s, %{person: person, visit: id})
  end

  defp denied(result), do: assert(result in [{:error, :not_found}, {:error, :forbidden}])

  defp inaccessible(actor, s) do
    org = s.org.id
    branch = s.branch.id
    denied(Customers.get(actor, org, s.customer.id))
    denied(Customers.update(actor, org, s.customer.id, %{name: "Forbidden"}))
    denied(Journal.list(actor, org, branch, s.day, :day))
    denied(Bookings.cancel(actor, org, Ecto.UUID.generate(), s.visit, "Forbidden"))
    denied(Reports.branch(actor, org, branch, s.day, s.day))
    denied(Organizations.get_branch(actor, org, branch))
    denied(Organizations.update_branch(actor, org, branch, %{name: "Forbidden"}))
    assert {:ok, customer} = Customers.get(s.owner.id, org, s.customer.id)
    assert customer.name == s.customer.name
    assert {:ok, unchanged} = Organizations.get_branch(s.owner.id, org, branch)
    assert unchanged.name == s.branch.name
    assert {:ok, [%{booking: booking}]} = Journal.list(s.owner.id, org, branch, s.day, :day)
    assert booking.id == s.visit and booking.status == :confirmed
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
    assert {:ok, _} = Customers.update(actor, s.org.id, s.customer.id, %{name: "Updated"})

    assert {:ok, _} =
             Organizations.update_branch(actor, s.org.id, s.branch.id, %{name: "Updated"})

    assert {:ok, _} = Bookings.cancel(actor, s.org.id, "matrix-cancel", s.visit, "Updated")
  end

  test "matching local ids never extend a platform session or a membership into another studio" do
    a = sample(provisioned_studio("matrix-one"))
    b = sample(provisioned_studio("matrix-two"))
    assert {a.branch.id, a.customer.id, a.visit} == {b.branch.id, b.customer.id, b.visit}
    inaccessible(a.owner.id, b)
    inaccessible(a.operator.id, b)
    inaccessible(account("Customer").id, b)
    conn = operator_visit_conn(a, "matrix-operator@example.test")

    assert {:ok, %{account_id: actor}} =
             Workplace.authenticate(Plug.Conn.get_session(conn, "workplace_staff"), "staff")

    inaccessible(actor, b)

    for path <- [
          "operations/clients?branch=#{b.branch.id}",
          "branches/#{b.branch.id}/journal",
          "reports/branch_report?branch=#{b.branch.id}",
          "settings?branch=#{b.branch.id}"
        ] do
      assert redirected_to(get(build_conn(), "/admin/organizations/#{b.org.id}/#{path}")) =~
               "/admin/sign-in"
    end

    assert {:ok, _} =
             Organizations.update_branch(a.owner.id, a.org.id, a.branch.id, %{name: "Owner"})

    manager(actor, a)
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

    assert {:ok, _} =
             Customers.update(reception.id, s.org.id, s.customer.id, %{name: "Reception"})

    admin = account()
    grant(s.owner, s.org, admin, :admin, [s.branch])
    own = account()
    grant(s.owner, s.org, own, :performer, [s.branch])
    {:ok, _} = Catalog.link_performer_account(s.owner.id, s.org.id, s.person.id, own.id)
    denied(Customers.update(own.id, s.org.id, s.customer.id, %{name: "Forbidden"}))
    denied(Reports.branch(own.id, s.org.id, s.branch.id, s.day, s.day))
    assert {:ok, %{id: branch}} = Organizations.get_branch(own.id, s.org.id, s.branch.id)
    assert branch == s.branch.id
    denied(Organizations.update_branch(own.id, s.org.id, s.branch.id, %{name: "Forbidden"}))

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
    denied(Journal.booking_history(own.id, s.org.id, peer_visit))
    denied(Bookings.cancel(own.id, s.org.id, "peer-cancel", peer_visit, "Forbidden"))
    assert {:ok, %{name: "Other"}} = Customers.get(s.owner.id, s.org.id, stranger.id)

    assert {:ok, %{status: :confirmed}} =
             Ritmica.Scheduling.Visit.get(s.owner.id, s.org.id, peer_visit)

    {:ok, _} =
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
    denied(Journal.list(custom.id, s.org.id, s.branch.id, s.day, :day))
    denied(Reports.branch(custom.id, s.org.id, s.branch.id, s.day, s.day))
    denied(Organizations.update_branch(custom.id, s.org.id, s.branch.id, %{name: "Forbidden"}))
    assert {:ok, %{name: "Updated"}} = Organizations.get_branch(custom.id, s.org.id, s.branch.id)
  end
end

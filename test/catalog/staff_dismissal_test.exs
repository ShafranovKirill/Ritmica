defmodule Ritmica.StaffDismissalTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Access, Audit, Bookings, Catalog, Identity}

  test "dismissal preserves history, revokes only local access and is idempotent" do
    s = studio()
    other = business(s.operator, "second", s.owner)
    employee = account("Trainer login")
    member = grant(s.owner, s.org, employee, :performer, [s.branch])
    grant(other.owner, other.org, employee, :admin, [other.branch])
    p = performer(s)
    {:ok, _} = Catalog.link_performer_account(s.owner.id, s.org.id, p.id, employee.id)
    shift(s, p)
    slot = selection(s, moment(s, ~T[10:00:00]), p)
    {:ok, [booking]} = Bookings.book(s.owner.id, s.org.id, "before", s.customer.id, [slot])

    assert {:error, {:upcoming, [%{id: ^booking, type: :visit}]}} =
             Identity.dismiss_staff(s.owner.id, s.org.id, {:member, member.id})

    assert {:ok, _} = Access.authorize(employee.id, s.org.id, :member)
    {:ok, _} = Bookings.cancel(s.owner.id, s.org.id, "cancel", booking, "По просьбе клиента")
    assert {:ok, _} = Identity.dismiss_staff(s.owner.id, s.org.id, {:performer, p.id})
    assert {:ok, _} = Identity.dismiss_staff(s.owner.id, s.org.id, {:member, member.id})
    assert Repo.reload!(member).dismissed_at
    assert {:error, _} = Access.authorize(employee.id, s.org.id, :member)
    assert {:ok, _} = Access.authorize(employee.id, other.org.id, :member)
    assert {:ok, []} = Catalog.branch_performers(s.owner.id, s.org.id, s.branch.id)

    assert {:ok, [archived]} =
             Catalog.branch_performers(s.owner.id, s.org.id, s.branch.id, include_dismissed: true)

    assert archived.id == p.id
    assert {:error, _} = Bookings.book(s.owner.id, s.org.id, "after", s.customer.id, [slot])
    assert {:ok, audit} = Audit.list_for_organization(s.owner.id, s.org.id)
    assert [%{actor_id: actor}] = Enum.filter(audit, &(&1.action == "performer.dismissed"))
    assert actor == s.owner.id

    # A later invitation creates a new period of access for this account.
    rehired = grant(s.owner, s.org, employee, :admin, [s.branch])
    assert {:ok, _} = Identity.dismiss_staff(s.owner.id, s.org.id, {:performer, p.id})
    assert {:ok, _} = Access.authorize(employee.id, s.org.id, :member)

    assert {:ok, %{person: nil}} =
             Ritmica.StaffDirectoryProfile.get(
               s.owner.id,
               s.org.id,
               :network,
               {:member, rehired.id}
             )

    assert {:ok, _} = Identity.dismiss_staff(s.owner.id, s.org.id, {:member, rehired.id})
    assert {:error, _} = Access.authorize(employee.id, s.org.id, :member)
  end

  test "roles and organization boundaries are enforced for account-only staff" do
    s = studio()
    other = business(s.operator, "other")
    admin = account("Administrator")
    member = grant(s.owner, s.org, admin, :admin, [s.branch])
    assert {:error, _} = Identity.dismiss_staff(admin.id, s.org.id, {:member, member.id})

    assert {:error, :not_found} =
             Identity.dismiss_staff(other.owner.id, other.org.id, {:member, member.id})

    assert {:ok, _} = Identity.dismiss_staff(s.owner.id, s.org.id, {:member, member.id})
    assert Repo.reload!(member).dismissed_at
  end
end

defmodule Ritmica.OrganizationsTest do
  use Ritmica.DataCase, async: true
  import Ecto.Query

  alias Ritmica.{Audit, Identity, Organizations}
  alias Ritmica.Identity.Membership
  alias Ritmica.Organizations.Organization

  test "onboarding is idempotent and creates one default branch" do
    operator = operator()
    attrs = %{name: "Studio", slug: "Fit-Studio"}
    branch = %{name: "Main", time_zone: "Europe/Moscow"}

    assert {:ok, org} = Organizations.create(operator.id, "studio-key", attrs, branch)
    assert {:ok, %{id: id}} = Organizations.create(operator.id, "studio-key", attrs, branch)
    assert org.id == id
    assert Repo.aggregate(Organization, :count) == 1
    assert Repo.aggregate(Ritmica.Organizations.Branch, :count) == 1

    assert {:error, :idempotency_conflict} =
             Organizations.create(operator.id, "studio-key", %{attrs | name: "Different"}, branch)

    assert {:error, %Ecto.Changeset{errors: [slug: _]}} =
             Organizations.create(
               operator.id,
               "second-key",
               %{attrs | slug: "FIT-STUDIO"},
               branch
             )

    assert {:error, %Ecto.Changeset{errors: [slug: _]}} =
             Organizations.create(operator.id, "reserved", %{attrs | slug: "admin"}, branch)

    assert {:error, %Ecto.Changeset{errors: [time_zone: _]}} =
             Organizations.create(operator.id, "bad-zone", attrs, %{
               branch
               | time_zone: "Bad/Zone"
             })

    assert {:error, :forbidden} = Organizations.create(account().id, "other", attrs, branch)
  end

  test "recording the manager's contact never grants access" do
    operator = operator()
    manager = account("Manager")
    %{org: org, owner: owner, branch: branch} = business(operator)

    assert {:ok, _} =
             Organizations.put_onboarding_card(operator.id, org.id, %{
               contact_name: manager.name,
               email: "manager@example.test",
               internal_note: "private"
             })

    assert {:ok, %{email: "manager@example.test"}} =
             Organizations.get_onboarding_card(operator.id, org.id)

    assert {:error, :forbidden} = Organizations.get_onboarding_card(owner.id, org.id)
    refute Repo.exists?(from(m in Membership, where: m.account_id == ^manager.id))
    assert {:error, :forbidden} = Organizations.get_branch(manager.id, org.id, branch.id)
  end

  test "one account has different roles in two organizations, with scoped IDs and immediate revocation" do
    operator = operator()
    member = account()
    first = business(operator, "first-company", member)
    second = business(operator, "second-company")
    second_branch = add_branch(second)
    membership = grant(second.owner, second.org, member, :admin, [second.branch])

    assert {:ok, [%{role: :owner}, %{role: :admin}]} =
             Organizations.list_for_account(member.id)

    assert {:ok, [%{slug: "first-company"}, %{slug: "second-company"}]} =
             Organizations.list_for_operator(operator.id)

    assert {:error, :forbidden} = Organizations.list_for_operator(member.id)
    assert {:ok, [%{role: :owner}]} = Identity.list_memberships(member.id, first.org.id)
    assert membership.role == :admin
    assert {:ok, [branch]} = Organizations.list_branches(member.id, second.org.id)
    assert branch.id == second.branch.id

    assert {:error, :not_found} =
             Organizations.get_branch(member.id, second.org.id, second_branch.id)

    assert {:error, :not_found} =
             Organizations.get_branch(member.id, first.org.id, second.branch.id)

    assert {:error, :forbidden} =
             Organizations.create_branch(member.id, second.org.id, %{
               name: "No",
               time_zone: "Etc/UTC"
             })

    assert {:error, :invalid_branch_grants} =
             Identity.invite(second.owner.id, second.org.id, account().id, :admin, [
               first.branch.id
             ])

    assert {:ok, _} = Identity.record_login(member.id, second.org.id)
    assert {:ok, _} = Identity.revoke_member(second.owner.id, second.org.id, member.id)

    assert {:error, :forbidden} =
             Organizations.get_branch(member.id, second.org.id, second.branch.id)

    assert {:error, :forbidden} = Identity.record_login(member.id, second.org.id)
    assert {:ok, _} = Organizations.get_branch(member.id, first.org.id, first.branch.id)
    assert {:ok, [%{role: :owner}]} = Organizations.list_for_account(member.id)

    assert {:ok, audit} = Audit.list_for_organization(second.owner.id, second.org.id)
    assert Enum.any?(audit, &(&1.action == "identity.login" and &1.actor_id == member.id))

    assert Enum.any?(
             audit,
             &(&1.action == "membership.revoked" and &1.subject_id == membership.id)
           )

    refute Enum.any?(audit, &(&1.organization_id == first.org.id))
  end

  test "invitations are account-bound, expire and can be consumed once or revoked" do
    %{org: org, owner: owner, branch: branch} = business(operator())
    recipient = account()

    assert {:ok, old} = Identity.invite(owner.id, org.id, recipient.id, :admin, [branch.id])
    assert {:ok, invite} = Identity.invite(owner.id, org.id, recipient.id, :admin, [branch.id])
    assert {:error, :invalid_invitation} = Identity.accept_invitation(recipient.id, old.token)
    assert {:error, :invalid_invitation} = Identity.accept_invitation(account().id, invite.token)
    assert {:ok, _} = Identity.accept_invitation(recipient.id, invite.token)
    assert {:error, :invalid_invitation} = Identity.accept_invitation(recipient.id, invite.token)

    assert {:ok, _} = Identity.revoke_member(owner.id, org.id, recipient.id)
    {:ok, expired} = Identity.invite(owner.id, org.id, recipient.id, :admin, [branch.id])

    Repo.update_all(from(i in Ritmica.Identity.Invitation, where: i.id == ^expired.id),
      set: [expires_at: DateTime.add(DateTime.utc_now(), -1)]
    )

    assert {:error, :invalid_invitation} = Identity.accept_invitation(recipient.id, expired.token)
    {:ok, new} = Identity.invite(owner.id, org.id, recipient.id, :admin, [branch.id])
    assert {:ok, _} = Identity.revoke_invitation(owner.id, org.id, new.id)
    assert {:error, :invalid_invitation} = Identity.accept_invitation(recipient.id, new.token)
    {:ok, next} = Identity.invite(owner.id, org.id, recipient.id, :admin, [branch.id])
    assert {:ok, _} = Identity.accept_invitation(recipient.id, next.token)
    assert {:ok, [_]} = Organizations.list_branches(recipient.id, org.id)
  end
end

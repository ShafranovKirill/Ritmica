defmodule Ritmica.OrganizationsTest do
  # Creating a schema takes locks on shared tables while its foreign keys are installed.
  use Ritmica.DataCase, async: false
  import Ecto.Query

  alias Ritmica.{Audit, Identity, Organizations}
  alias Ritmica.Identity.Membership
  alias Ritmica.Organizations.Organization

  test "the platform administrator edits the organization name and private contacts atomically" do
    platform = operator()
    s = business(platform)
    rename = %{"name" => "Студия танца"}
    revision = Repo.revision(s.org)

    assert {:error, :forbidden} =
             Organizations.update_operator_profile(s.owner.id, s.org.id, rename, revision, :new)

    assert {:ok, renamed} =
             Organizations.update_operator_profile(platform.id, s.org.id, rename, revision, :new)

    assert renamed.name == rename["name"]
    assert {:error, :not_found} = Organizations.get_onboarding_card(platform.id, s.org.id)

    assert {:error, :stale_editor} =
             Organizations.update_operator_profile(platform.id, s.org.id, rename, revision, :new)

    revision = Repo.revision(renamed)
    invalid = %{"name" => "Пилатес", "contact_name" => "Анна", "email" => "invalid"}

    assert {:error, %Ecto.Changeset{}} =
             Organizations.update_operator_profile(platform.id, s.org.id, invalid, revision, :new)

    assert Repo.reload!(renamed).name == renamed.name
    attrs = Map.merge(invalid, %{"email" => "anna@example.test", "position" => "Директор"})

    assert {:ok, org} =
             Organizations.update_operator_profile(platform.id, s.org.id, attrs, revision, :new)

    revision = Repo.revision(org)
    assert {:ok, card} = Organizations.get_onboarding_card(platform.id, org.id)
    assert card.position == "Директор"
    assert card.email == "anna@example.test"
    assert org.name == "Пилатес"

    assert {:error, :stale_editor} =
             Organizations.update_operator_profile(platform.id, org.id, rename, revision, :new)

    assert {:ok, _} =
             Organizations.update_operator_profile(
               platform.id,
               org.id,
               %{"email" => "new@example.test"},
               revision,
               Repo.revision(card)
             )

    assert {:ok, changed} = Organizations.get_onboarding_card(platform.id, org.id)
    assert changed.position == "Директор" and changed.email == "new@example.test"

    assert {:error, :stale_editor} =
             Organizations.update_operator_profile(
               platform.id,
               org.id,
               rename,
               revision,
               Repo.revision(card)
             )
  end

  test "platform administration and ownership use separate grants" do
    platform = operator()
    s = business(platform)
    branch = add_branch(s)
    manager = account()
    grant(s.owner, s.org, manager, :admin, [s.branch])
    assert {:ok, _} = Organizations.list_for_operator(platform.id)
    assert {:error, :forbidden} = Organizations.list_for_operator(s.owner.id)
    assert {:error, :forbidden} = Organizations.list_for_operator(manager.id)
    assert {:error, :forbidden} = Identity.role_settings(s.owner.id, s.org.id)
    assert {:ok, _} = Identity.role_settings(s.org.created_by_id, s.org.id)
    assert {:ok, _} = Organizations.get_branch(s.owner.id, s.org.id, branch.id)
    assert {:error, :not_found} = Organizations.get_branch(manager.id, s.org.id, branch.id)

    assert {:error, %Ecto.Changeset{}} =
             Identity.create_role(
               s.org.created_by_id,
               s.org.id,
               "Администратор платформы",
               :admin,
               %{},
               :any
             )
  end

  test "custom roles are local to the organization and apply their current features and flags" do
    s = business(operator())
    person = account()
    policy = %{"book" => true, "view_contacts" => true, "network_catalog" => true}

    assert {:ok, key} =
             Identity.create_role(
               s.org.created_by_id,
               s.org.id,
               " Координатор ",
               :admin,
               policy,
               :any
             )

    assert {:error, %Ecto.Changeset{errors: [name: _]}} =
             Identity.create_role(
               s.org.created_by_id,
               s.org.id,
               "координатор",
               :performer,
               %{},
               :any
             )

    assert {:error, %Ecto.Changeset{errors: [name: _]}} =
             Identity.create_role(
               s.org.created_by_id,
               s.org.id,
               "Администратор",
               :admin,
               %{},
               :any
             )

    assert {:error, :invalid_role} =
             Identity.create_role(s.org.created_by_id, s.org.id, "Второй", :owner, %{}, :any)

    assert {:error, :invalid_role} =
             Identity.create_role(
               s.org.created_by_id,
               s.org.id,
               "Второй",
               :performer,
               %{"network_catalog" => true},
               :any
             )

    other = business(operator(), "other-org")

    assert {:error, :invalid_role} =
             Identity.invite(other.owner.id, other.org.id, person.id, key, [other.branch.id])

    assert {:error, :invalid_role} =
             Identity.update_custom_role(
               other.org.created_by_id,
               other.org.id,
               key,
               "X",
               %{},
               :any
             )

    assert {:ok, invite} = Identity.invite(s.owner.id, s.org.id, person.id, key, [s.branch.id])

    assert {:ok, %{role: ^key, role_name: "Координатор"}} =
             Identity.invitation_details(person.id, invite.token)

    assert {:ok, member} = Identity.accept_invitation(person.id, invite.token)
    assert member.custom_role == key
    assert {:ok, %{view_contacts: true}} = Ritmica.Access.authorize(person.id, s.org.id, :book)
    assert {:error, :forbidden} = Ritmica.Access.authorize(person.id, s.org.id, :finance)
    assert {:error, :forbidden} = Ritmica.Access.authorize(person.id, s.org.id, :network_catalog)

    assert {:error, :forbidden} =
             Identity.create_role(person.id, s.org.id, "Другая", :admin, %{}, :any)

    assert {:ok, settings} = Identity.role_settings(s.org.created_by_id, s.org.id)

    assert {:ok, ^key} =
             Identity.update_custom_role(
               s.org.created_by_id,
               s.org.id,
               key,
               "Консультант",
               %{},
               settings.role_revision
             )

    assert {:error, :stale_editor} =
             Identity.update_custom_role(
               s.org.created_by_id,
               s.org.id,
               key,
               "Другая",
               policy,
               settings.role_revision
             )

    assert {:ok, %{view_contacts: false}} = Ritmica.Access.authorize(person.id, s.org.id, :member)
    assert {:error, :forbidden} = Ritmica.Access.authorize(person.id, s.org.id, :book)

    assert {:ok, %{custom_role: nil}} =
             Identity.update_member_access(s.owner.id, s.org.id, member.id, [s.branch.id], %{
               "role" => "admin"
             })

    assert {:ok, _} = Ritmica.Access.authorize(person.id, s.org.id, :book)

    assert {:ok, %{custom_role: ^key}} =
             Identity.update_member_access(s.owner.id, s.org.id, member.id, [s.branch.id], %{
               "role" => key
             })

    assert {:error, :forbidden} = Ritmica.Access.authorize(person.id, s.org.id, :book)
  end

  test "reception has its own preset, policy and branch scope through invitation and reassignment" do
    s = business(operator())
    person = account()
    member = grant(s.owner, s.org, person, :reception, [s.branch])
    other = add_branch(s)
    assert member.role_profile == :reception
    assert {:ok, %{view_contacts: true}} = Ritmica.Access.authorize(person.id, s.org.id, :book)
    assert {:error, :forbidden} = Ritmica.Access.authorize(person.id, s.org.id, :finance)
    assert {:error, :not_found} = Organizations.get_branch(person.id, s.org.id, other.id)

    assert {:ok, :admin} =
             Identity.update_role(
               s.org.created_by_id,
               s.org.id,
               :admin,
               %{"finance" => true},
               :any
             )

    assert {:error, :forbidden} = Ritmica.Access.authorize(person.id, s.org.id, :finance)

    assert {:ok, :reception} =
             Identity.update_role(
               s.org.created_by_id,
               s.org.id,
               :reception,
               %{"book" => false, "view_contacts" => false},
               :any
             )

    assert {:error, :forbidden} = Ritmica.Access.authorize(person.id, s.org.id, :book)

    assert {:ok, %{view_contacts: false}} =
             Ritmica.Access.authorize(person.id, s.org.id, :customers)

    assert {:ok, %{role_profile: nil}} =
             Identity.update_member_access(s.owner.id, s.org.id, member.id, [s.branch.id], %{
               "role" => "admin"
             })

    assert {:ok, _} = Ritmica.Access.authorize(person.id, s.org.id, :finance)
  end

  test "role decisions apply immediately within the organization and branch assignments stay independent" do
    s = business(operator())
    person = account()
    peer = account()
    member = grant(s.owner, s.org, person, :admin, [s.branch])
    grant(s.owner, s.org, peer, :admin, [], all_branches: true)
    extra = add_branch(s)
    assert {:ok, _} = Organizations.get_branch(peer.id, s.org.id, extra.id)
    assert {:error, :not_found} = Organizations.get_branch(person.id, s.org.id, extra.id)
    assert {:error, :forbidden} = Identity.update_role(person.id, s.org.id, :admin, %{}, :any)

    rules = %{
      "create_customer" => false,
      "view_contacts" => true,
      "network_catalog" => true,
      "edit_branch" => true
    }

    assert {:ok, :admin} =
             Identity.update_role(s.org.created_by_id, s.org.id, :admin, rules, :any)

    assert {:ok, _} = Ritmica.Catalog.create_category(peer.id, s.org.id, %{name: "Shared"})

    assert {:error, :forbidden} =
             Ritmica.Catalog.create_category(person.id, s.org.id, %{name: "Other"})

    assert {:ok, _} =
             Organizations.update_branch(person.id, s.org.id, s.branch.id, %{name: "New"})

    assert {:error, :not_found} =
             Organizations.update_branch(person.id, s.org.id, extra.id, %{name: "Other"})

    for actor <- [person, peer] do
      assert {:error, :forbidden} = Ritmica.Customers.create(actor.id, s.org.id, s.branch.id, %{})

      assert {:ok, %{view_contacts: true}} =
               Ritmica.Access.authorize(actor.id, s.org.id, :customers)
    end

    assert {:error, :stale_editor} =
             Identity.update_role(s.org.created_by_id, s.org.id, :admin, %{}, "old")

    assert {:error, :invalid_role} =
             Identity.update_role(
               s.org.created_by_id,
               s.org.id,
               :admin,
               %{"unknown" => true},
               :any
             )

    assert {:ok, _} =
             Identity.update_member_access(s.owner.id, s.org.id, member.id, [], %{
               "all_branches" => true
             })

    assert {:ok, _} = Organizations.get_branch(person.id, s.org.id, extra.id)

    assert {:ok, _} =
             Identity.update_member_access(s.owner.id, s.org.id, member.id, [s.branch.id], %{
               "all_branches" => false
             })

    assert {:error, :not_found} = Organizations.get_branch(person.id, s.org.id, extra.id)
    other = business(operator(), "other-rbac")
    grant(other.owner, other.org, person, :admin, [other.branch])

    assert {:ok, %{view_contacts: false}} =
             Ritmica.Access.authorize(person.id, other.org.id, :create_customer)
  end

  test "mode is persisted, checked on replay, and retained by resumable drafts" do
    platform = operator()
    attrs = %{name: "Solo", slug: "solo", mode: :master}
    branch = %{name: "Main", time_zone: "Europe/Moscow"}

    assert {:ok, %{mode: :master, id: id}} =
             Organizations.create(platform.id, "mode", attrs, branch)

    assert {:ok, %{id: ^id}} = Organizations.create(platform.id, "mode", attrs, branch)

    assert {:error, :idempotency_conflict} =
             Organizations.create(platform.id, "mode", Map.delete(attrs, :mode), branch)

    assert [["Solo"]] =
             Repo.query!(
               "SELECT name FROM public.organization_profiles WHERE organization_id=$1",
               [id]
             ).rows

    assert {:ok, draft} = Ritmica.Organizations.Onboarding.start(platform.id, :master)

    assert {:ok, %{scenario_version: 1, revision: 1, mode: :master}} =
             Ritmica.Organizations.Onboarding.get(platform.id, draft.id)
  end

  test "onboarding is idempotent and creates one default branch" do
    operator = operator()
    attrs = %{name: "Studio", slug: "Fit-Studio"}
    branch = %{name: "Main", time_zone: "Europe/Moscow"}

    assert {:ok, org} = Organizations.create(operator.id, "studio-key", attrs, branch)
    assert {:ok, %{id: id}} = Organizations.create(operator.id, "studio-key", attrs, branch)
    assert org.id == id
    assert Repo.aggregate(Organization, :count) == 1
    assert {:ok, [%{default: true}]} = Organizations.branches_for_operator(operator.id, org.id)

    assert %{host: "fit-studio.ritmica.local", permanent: true} =
             Ritmica.SiteAddresses.permanent(org.id)

    assert Repo.aggregate(Ritmica.Organizations.Branch, :count) == 0

    assert {:error, :idempotency_conflict} =
             Organizations.create(operator.id, "studio-key", %{attrs | name: "Different"}, branch)

    assert {:error, %Ecto.Changeset{errors: [slug: _]}} =
             Organizations.create(
               operator.id,
               "second-key",
               %{attrs | slug: "FIT-STUDIO"},
               branch
             )

    for slug <- ["admin", "panel", "operator"] do
      assert {:error, %Ecto.Changeset{errors: [slug: _]}} =
               Organizations.create(
                 operator.id,
                 "reserved-#{slug}",
                 %{attrs | slug: slug},
                 branch
               )
    end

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
               phone: "+1 (202) 555-0142",
               email: "manager@example.test",
               internal_note: "private"
             })

    assert {:ok, %{email: "manager@example.test", phone: "+12025550142"}} =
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

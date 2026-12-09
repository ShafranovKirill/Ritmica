defmodule Ritmica.AdminDeploymentTest do
  # The onboarding tests install foreign keys to shared tables.
  use Ritmica.DataCase, async: false

  alias Ritmica.{Organizations, Publication, SiteAddresses}
  alias Ritmica.Organizations.Onboarding

  test "operator resumes an unfinished draft and a retry returns one organization and invitation" do
    operator = operator()
    visitor = account("Visitor")
    assert {:ok, draft} = Onboarding.start(operator.id)
    assert {:error, :forbidden} = Onboarding.get(visitor.id, draft.id)

    assert {:ok, partial} = Onboarding.save(operator.id, draft.id, 1, 1, %{"name" => "Pilates"})
    assert {:ok, ^partial} = Onboarding.get(operator.id, draft.id)
    assert {:error, {:stale, 2}} = Onboarding.save(operator.id, draft.id, 1, 1, %{})

    assert {:ok, complete} =
             Onboarding.save(operator.id, draft.id, 2, 2, %{
               "branch_name" => "Main",
               "time_zone" => "Europe/Moscow",
               "contact_name" => "Business contact",
               "email" => "contact@example.test",
               "owner_name" => "Owner",
               "owner_email" => "owner@example.test",
               "blocks" => ["online_booking"]
             })

    assert {:ok, %{next: :address, organization_id: org, invitation_id: invite} = result} =
             Onboarding.finish(operator.id, draft.id, complete.revision, "finish")

    assert {:ok, ^result} = Onboarding.finish(operator.id, draft.id, complete.revision, "finish")

    assert {:error, :already_finished} =
             Onboarding.finish(operator.id, draft.id, complete.revision, "other")

    assert {:ok, [%{id: ^org}]} = Organizations.list_for_operator(operator.id)
    assert %{organization_id: ^org} = Repo.get!(Ritmica.Identity.Invitation, invite)
  end

  test "publication requires the current approved revision and a verified primary address" do
    operator = operator()
    studio = business(operator, "revision-site")
    actor = operator.id
    owner = studio.owner.id
    org = studio.org.id

    assert {:ok, _} = Organizations.set_blocks(actor, org, [:online_booking])
    assert {:ok, %{revision: 1}} = Publication.save_draft(owner, org, %{})
    assert {:ok, _} = Publication.mark_ready(owner, org, 1)
    assert {:error, :address_not_ready} = Publication.publish(actor, org, 1, "no-address")

    assert {:ok, address} = SiteAddresses.claim(actor, org, :subdomain, "Available")
    assert {:error, :address_not_ready} = SiteAddresses.set_primary(actor, org, address.id)
    assert {:ok, _} = SiteAddresses.verify(actor, org, address.id)
    assert {:ok, _} = SiteAddresses.set_primary(actor, org, address.id)

    assert {:ok, failed} = SiteAddresses.claim(actor, org, :subdomain, "unavailable")
    assert {:error, :verification_unavailable} = SiteAddresses.verify(actor, org, failed.id)

    assert {:ok, %{revision: 2, ready_revision: nil}} =
             Publication.save_draft(owner, org, %{"theme" => %{"color" => "blue"}}, 1)

    assert {:error, {:stale, 2}} = Publication.publish(actor, org, 1, "stale")
    assert {:error, :publication_not_ready} = Publication.publish(actor, org, 2, "fresh")
    assert {:error, :publication_not_ready} = Publication.publish(owner, org, 2, "fresh")
    assert {:ok, _} = Publication.mark_ready(owner, org, 2)

    assert {:ok, %{url: "https://available.ritmica.local/form"} = version} =
             Publication.publish(actor, org, 2, "fresh")

    assert {:ok, ^version} = Publication.publish(actor, org, 2, "fresh")
    assert {:ok, "revision-site"} = Publication.subdomain_slug("available.ritmica.local")
  end

  test "invitation lists enforce branch scopes and the server limit" do
    operator = operator()
    s = business(operator, "registry-scope")
    admin = account("Desk")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    guest = account("Pending")

    assert {:ok, _} =
             Ritmica.Identity.invite(s.owner.id, s.org.id, guest.id, :admin, [s.branch.id])

    branch = s.branch.id
    org = s.org.id

    assert {:error, :forbidden} =
             Ritmica.Registries.list(admin.id, org, :invitations, %{branch_id: branch})

    assert {:error, :invalid_filters} =
             Ritmica.Registries.list(s.owner.id, org, :invitations, %{limit: 101})

    assert {:ok, %{rows: [row], next: nil}} =
             Ritmica.Registries.list(s.owner.id, org, :invitations, %{
               branch_id: branch,
               status: :pending,
               limit: 1
             })

    assert row.account_id == guest.id
    refute Map.has_key?(row, :token_hash)
  end

  test "an operator confirms the same block plan and a stale plan is rejected" do
    operator = operator()
    s = business(operator, "onboarding-blocks")
    org = s.org.id
    actor = operator.id
    assert {:ok, _} = Organizations.set_blocks(actor, org, [:online_booking, :payments])

    assert {:ok, %{disabled: [:payments], revision: revision}} =
             Organizations.preview_blocks(actor, org, [:online_booking])

    assert {:ok, _} = Organizations.set_blocks(actor, org, [:payments])

    assert {:error, :stale_preview} =
             Organizations.set_blocks(actor, org, [:online_booking], revision)

    assert {:ok, %{revision: current}} =
             Organizations.preview_blocks(actor, org, [:online_booking])

    assert {:ok, %{enabled_blocks: [:online_booking]}} =
             Organizations.set_blocks(actor, org, [:online_booking], current)
  end

  test "optional registries require enabled organization blocks" do
    operator = operator()
    s = business(operator, "optional-registry")
    actor = s.owner.id
    org = s.org.id
    assert {:error, :block_disabled} = Ritmica.Registries.list(actor, org, :segments)

    assert {:ok, _} =
             Organizations.set_blocks(operator.id, org, [:crm, :advertising, :reports_and_payroll])

    for kind <- [:segments, :campaigns, :advertising, :payroll, :deliveries, :exchange, :waitlist] do
      assert {:ok, %{rows: [], next: nil}} = Ritmica.Registries.list(actor, org, kind)
    end

    assert {:ok, %{rows: [_ | _]}} = Ritmica.Registries.list(actor, org, :audit)
  end
end

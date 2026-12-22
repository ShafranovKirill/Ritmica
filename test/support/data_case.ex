defmodule Ritmica.DataCase do
  use ExUnit.CaseTemplate

  using do
    quote do
      alias Ritmica.Repo
      import Ritmica.TestFixtures
    end
  end

  setup tags do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Ritmica.Repo, shared: not tags.async)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    :ok
  end
end

defmodule Ritmica.TestFixtures do
  alias Ritmica.{Identity, Organizations, Repo, Spaces}
  alias Ritmica.Organizations.{Branch, Organization}

  def account(name \\ "User") do
    {:ok, account} = Identity.create_account(%{name: name})
    account
  end

  def operator do
    {:ok, account} = Identity.provision_operator("Operator")
    account
  end

  def business(operator, slug \\ "test-studio", owner \\ account("Owner"), mode \\ :pro) do
    # Fixtures for workflows that still exercise the existing public tables.
    organization =
      %Organization{
        created_by_id: operator.id,
        creation_key: slug,
        creation_fingerprint:
          Organizations.fingerprint({slug, slug, "Main", "Europe/Moscow", nil})
      }
      |> Organization.changeset(%{name: slug, slug: slug, mode: mode})
      |> Repo.insert!()

    branch =
      Repo.insert!(%Branch{
        organization_id: organization.id,
        default: true,
        name: "Main",
        time_zone: "Europe/Moscow"
      })

    :ok =
      Spaces.put_settings(operator.id, branch, [Spaces.default_attrs()],
        new_branch: true,
        audit: false
      )

    grant(operator, organization, owner, :owner)
    {:ok, [branch]} = Organizations.list_branches(owner.id, organization.id)
    %{org: organization, owner: owner, branch: branch}
  end

  def provisioned_business(slug, owner \\ account("Owner"), mode \\ :pro) do
    operator = operator()

    {:ok, org} =
      Organizations.create(operator.id, slug, %{name: slug, slug: slug, mode: mode}, %{
        name: "Main",
        spaces: [Spaces.default_attrs()],
        time_zone: "Europe/Moscow"
      })

    grant(operator, org, owner, :owner)
    {:ok, [branch]} = Organizations.list_branches(owner.id, org.id)
    %{operator: operator, org: org, owner: owner, branch: branch}
  end

  def grant(actor, organization, recipient, role, branches \\ [], opts \\ []) do
    {:ok, invitation} =
      Identity.invite(
        actor.id,
        organization.id,
        recipient.id,
        role,
        Enum.map(branches, & &1.id),
        opts
      )

    {:ok, membership} = Identity.accept_invitation(recipient.id, invitation.token)
    membership
  end

  def publish_site(operator, owner, org) do
    alias Ritmica.{Publication, SiteAddresses}

    {:ok, page} = Publication.preview(owner.id, org.id)
    {:ok, address} = SiteAddresses.claim(operator.id, org.id, :subdomain, org.slug)
    {:ok, _} = SiteAddresses.verify(operator.id, org.id, address.id)
    {:ok, _} = SiteAddresses.set_primary(operator.id, org.id, address.id)
    {:ok, _} = Publication.mark_ready(owner.id, org.id, page.revision)
    Publication.publish(operator.id, org.id, page.revision, "test-release:#{page.revision}")
  end

  def add_branch(%{owner: owner, org: organization}, name \\ "Second") do
    {:ok, branch} =
      Organizations.create_branch(owner.id, organization.id, %{
        name: name,
        spaces: [Spaces.default_attrs()],
        time_zone: "Asia/Yekaterinburg"
      })

    branch
  end
end

defmodule Ritmica.TestSiteAddressVerifier do
  def verify(address) do
    if String.starts_with?(address.host, "unavailable."),
      do: {:error, :provider_unavailable},
      else: {:ok, %{ownership: :verified, dns: :verified, https: :verified}}
  end
end

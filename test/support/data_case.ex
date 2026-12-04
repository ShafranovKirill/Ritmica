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
  alias Ritmica.{Identity, Organizations}

  def account(name \\ "User") do
    {:ok, account} = Identity.create_account(%{name: name})
    account
  end

  def operator do
    {:ok, account} = Identity.provision_operator("Operator")
    account
  end

  def business(operator, slug \\ "test-studio", owner \\ account("Owner")) do
    {:ok, organization} =
      Organizations.create(operator.id, slug, %{name: slug, slug: slug}, %{
        name: "Main",
        time_zone: "Europe/Moscow"
      })

    grant(operator, organization, owner, :owner)
    {:ok, [branch]} = Organizations.list_branches(owner.id, organization.id)
    %{org: organization, owner: owner, branch: branch}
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

  def add_branch(%{owner: owner, org: organization}, name \\ "Second") do
    {:ok, branch} =
      Organizations.create_branch(owner.id, organization.id, %{
        name: name,
        time_zone: "Asia/Yekaterinburg"
      })

    branch
  end
end

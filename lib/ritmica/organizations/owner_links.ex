defmodule Ritmica.Organizations.OwnerLinks do
  @moduledoc "Ownership fields synchronized with the active membership list for Setup."
  use Ecto.Schema
  @schema_prefix "public"
  @primary_key {:organization_id, :id, autogenerate: false}
  schema "organization_profiles" do
    field(:counterparty_id, :id)
    field(:setup_owner_id, :id)
    field(:setup_step, Ecto.Enum, values: [:profile, :complete])
  end

  alias Ritmica.Organizations.SetupSources.Membership
  alias Ritmica.Repo
  import Ecto.Query
  import Ecto.Changeset

  def sync(org) do
    profile = Repo.get!(__MODULE__, org)

    active =
      Repo.all(
        from(m in Membership,
          where: m.organization_id == ^org and m.role == :owner and is_nil(m.revoked_at),
          order_by: m.account_id,
          select: m.account_id
        )
      )

    with :ok <- verify_owners(org, active), do: sync_active(profile, active)
  end

  defp verify_owners(org, active) do
    if Ritmica.RelationRead.enabled?(:d) do
      Ritmica.RelationRead.grouped(
        Ritmica.Setup.RelationDirectory,
        {:setup, :active_owners},
        {:company, org},
        Enum.map(active, &{:account, &1})
      )
    else
      :ok
    end
  end

  defp sync_active(profile, active) do
    changes =
      if profile.counterparty_id && profile.counterparty_id not in active,
        do: [counterparty_id: nil],
        else: []

    # Keep managed scheduling enabled while a pending studio waits for its next owner.
    changes =
      if profile.setup_step == :profile && active != [] &&
           profile.setup_owner_id not in active do
        Keyword.put(changes, :setup_owner_id, hd(active))
      else
        changes
      end

    Repo.update(change(profile, changes))
  end
end

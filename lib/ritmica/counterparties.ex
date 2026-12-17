defmodule Ritmica.Counterparties do
  use Ecto.Schema
  import Ecto.Query
  import Ecto.Changeset
  alias Ritmica.{Access, Audit, Identity, Organizations, Repo, Workplace}
  alias Identity.{Account, Membership}
  alias Organizations.{Organization, OwnerSetup}

  @schema_prefix "public"
  @primary_key {:account_id, :id, autogenerate: false}
  schema "counterparties" do
    for field <-
          ~w(owner_kind legal_name country tax_id phone director_last_name director_first_name director_patronymic)a do
      field(field, :string, redact: true)
    end
  end

  def directory(actor), do: directory(actor, :all)
  def directory_page(actor, page), do: directory(actor, {:page, page})
  def lookup(actor, id), do: directory(actor, {:id, id})

  defp directory(actor, criteria) do
    Access.run_operator(actor, fn ->
      query =
        from(p in __MODULE__,
          join: a in Account,
          on: a.id == p.account_id,
          left_join: c in Workplace.Credential,
          on: c.account_id == a.id,
          order_by: [a.name, a.id],
          select: %{profile: p, id: a.id, name: a.name, email: c.address}
        )

      result =
        case criteria do
          :all -> %{rows: Repo.all(query)}
          {:page, page} -> Ritmica.ListPage.read(query, page)
          {:id, id} -> %{rows: Repo.all(where(query, [_, a], a.id == ^id))}
        end

      ids = Enum.map(result.rows, & &1.id)

      links =
        Repo.all(
          from(m in Membership,
            join: o in Organization,
            on: o.id == m.organization_id,
            where: m.account_id in ^ids and m.role == :owner and is_nil(m.revoked_at),
            order_by: [o.name, o.id],
            select: %{
              account_id: m.account_id,
              id: o.id,
              name: o.name
            }
          )
        )

      by_account = Enum.group_by(links, & &1.account_id)
      rows = Enum.map(result.rows, &Map.put(&1, :organizations, Map.get(by_account, &1.id, [])))

      case criteria do
        :all -> {:ok, rows}
        {:id, _} -> Access.found(List.first(rows))
        {:page, _} -> {:ok, %{result | rows: rows}}
      end
    end)
  end

  def create(actor, attrs) do
    Access.run_operator(actor, fn ->
      with {:ok, account} <- Identity.create_account(%{name: attrs["name"]}),
           {:ok, _} <-
             Workplace.provision_staff_password(
               account.id,
               nil,
               attrs["email"],
               attrs["password"] || ""
             ),
           {:ok, profile} <-
             %__MODULE__{account_id: account.id} |> changeset(attrs) |> Repo.insert(),
           {:ok, _} <- Audit.record(actor, nil, "counterparty.created", account.id),
           do: {:ok, profile}
    end)
  end

  def update(actor, id, attrs) do
    Access.run_operator(actor, fn ->
      with {:ok, profile} <- Access.found(Repo.get(__MODULE__, id)),
           {:ok, _} <- Account.changeset(Repo.get!(Account, id), attrs) |> Repo.update(),
           {:ok, saved} <- changeset(profile, attrs) |> Repo.update(),
           {:ok, _} <- Audit.record(actor, nil, "counterparty.updated", id),
           do: {:ok, saved}
    end)
  end

  defp changeset(profile, attrs) do
    changes =
      profile
      |> cast(attrs, __schema__(:fields) -- [:account_id])
      |> validate_required(:owner_kind)
      |> validate_inclusion(:owner_kind, ~w(individual self_employed sole_trader legal_entity))

    if get_field(changes, :owner_kind) == "legal_entity" do
      changes
      |> validate_required([:legal_name, :tax_id])
      |> validate_format(:tax_id, ~r/\A[0-9]{10}\z/)
    else
      changes
    end
  end

  def assign_owner(actor, org, id) when is_integer(org) and is_integer(id) do
    Access.run_operator(actor, fn ->
      Ritmica.OrganizationStorage.run(org, fn ->
        with {:ok, _} <- Organizations.lock(org),
             {:ok, _} <- Access.found(Repo.get(__MODULE__, id)),
             {:ok, member} <- grant(org, id),
             {:ok, _} <-
               sync_profile(org),
             {:ok, _} <- Audit.record(actor, org, "operator.counterparty_assigned", id) do
          Identity.revoke_pending_invitations(org, id)
          {:ok, member}
        end
      end)
    end)
  end

  def assign_owner(_, _, _), do: {:error, :not_found}

  defp sync_profile(org) do
    profile = Repo.get!(OwnerSetup, org)

    active =
      Repo.all(
        from(m in Membership,
          where: m.organization_id == ^org and m.role == :owner and is_nil(m.revoked_at),
          order_by: m.account_id,
          select: m.account_id
        )
      )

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

  defp grant(org, id) do
    case Repo.get_by(Membership, organization_id: org, account_id: id) do
      nil -> Repo.insert(%Membership{organization_id: org, account_id: id, role: :owner})
      %{role: :owner} = m -> m |> change(revoked_at: nil, dismissed_at: nil) |> Repo.update()
      _ -> {:error, :role_conflict}
    end
  end

  def revoke(actor, org, id) when is_integer(org) and is_integer(id) do
    result =
      Access.run_operator(actor, fn ->
        Ritmica.OrganizationStorage.run(org, fn ->
          with {:ok, _} <- Organizations.lock(org),
               {:ok, m} <-
                 Access.found(
                   Repo.get_by(Membership, organization_id: org, account_id: id, role: :owner)
                 ),
               {:ok, _} <- m |> change(revoked_at: DateTime.utc_now()) |> Repo.update(),
               {:ok, _} <- sync_profile(org),
               {:ok, event} <- Audit.record(actor, org, "membership.revoked", m.id) do
            Identity.revoke_pending_invitations(org, id)
            {:ok, event}
          end
        end)
      end)

    if match?({:ok, _}, result),
      do:
        Phoenix.PubSub.broadcast(
          Ritmica.PubSub,
          Workplace.access_topic(id),
          :workplace_access_changed
        )

    result
  end

  def revoke(_, _, _), do: {:error, :not_found}
end

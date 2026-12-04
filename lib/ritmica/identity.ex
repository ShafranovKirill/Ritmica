defmodule Ritmica.Identity do
  @moduledoc """
  Accounts and access grants. Account creation, operator provisioning and recorded
  logins are trusted integration or release-console operations.
  """
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, Organizations, Repo, Workplace}
  alias Ritmica.Identity.{Account, Invitation, Membership}
  alias Ritmica.Organizations.Branch

  @invitation_lifetime 7 * 24 * 60 * 60

  def create_account(attrs), do: %Account{} |> Account.changeset(attrs) |> Repo.insert()

  def provision_operator(name) do
    %Account{operator: true}
    |> Account.changeset(%{name: name})
    |> Repo.insert()
  end

  def record_login(account_id, organization_id \\ nil)

  def record_login(account_id, nil) when is_integer(account_id) do
    with {:ok, _} <- Access.found(Repo.get(Account, account_id)),
         do: Audit.record(account_id, nil, "identity.login")
  end

  def record_login(account_id, organization_id) do
    Access.run(account_id, organization_id, :member, fn _ ->
      Audit.record(account_id, organization_id, "identity.login")
    end)
  end

  def list_memberships(actor, organization_id) do
    Access.run(actor, organization_id, :manage, fn _ ->
      {:ok,
       Repo.all(
         from(m in Membership, where: m.organization_id == ^organization_id, order_by: m.id)
       )}
    end)
  end

  def invite(actor, organization_id, account_id, role, branch_ids \\ [], opts \\ [])

  def invite(actor, organization_id, account_id, role, branch_ids, opts)
      when is_integer(account_id) and role in [:owner, :admin, :performer] and is_list(branch_ids) do
    Repo.transact(fn ->
      with {:ok, organization} <- Organizations.lock(organization_id),
           :ok <- can_invite(actor, organization_id, role),
           {:ok, _} <- Access.found(Repo.get(Account, account_id)),
           :ok <- validate_grants(organization_id, role, branch_ids),
           :ok <- active_member_absent(organization_id, account_id) do
        issue_invitation(actor, organization, account_id, role, Enum.uniq(branch_ids), opts)
      end
    end)
  end

  def invite(_, _, _, _, _, _), do: {:error, :invalid_invitation}

  def invite_staff(actor, org, address, name, role, branch_ids, opts \\ [])
      when role in [:owner, :admin, :performer] and is_list(branch_ids) do
    Repo.transact(fn ->
      with {:ok, _} <- Organizations.lock(org),
           :ok <- can_invite(actor, org, role),
           :ok <- validate_grants(org, role, branch_ids),
           {:ok, account_id} <- Workplace.find_or_provision(address, name),
           {:ok, invitation} <- invite(actor, org, account_id, role, branch_ids, opts) do
        {:ok, Map.put(invitation, :account_id, account_id)}
      end
    end)
  end

  def accept_invitation(actor, token)
      when is_integer(actor) and is_binary(token) and byte_size(token) == 43 do
    Repo.transact(fn ->
      query =
        from(i in Invitation, where: i.token_hash == ^hash(token) and i.account_id == ^actor)

      with %Invitation{organization_id: organization_id} <- Repo.one(query),
           {:ok, _} <- Organizations.lock(organization_id),
           %Invitation{accepted_at: nil, revoked_at: nil} = invitation <- Repo.one(query),
           :gt <- DateTime.compare(invitation.expires_at, DateTime.utc_now()),
           :ok <- active_member_absent(organization_id, actor) do
        consume_invitation(invitation)
      else
        {:error, :already_member} = error -> error
        _ -> {:error, :invalid_invitation}
      end
    end)
  end

  def accept_invitation(_, _), do: {:error, :invalid_invitation}

  def set_bulk_cancellation_access(actor, organization_id, membership_id, granted)
      when is_integer(membership_id) and is_boolean(granted) do
    Access.run_locked(actor, organization_id, :manage, "FOR NO KEY UPDATE", fn _ ->
      with {:ok, member} <-
             Access.found(
               Repo.one(
                 from(m in Membership,
                   where:
                     m.id == ^membership_id and m.organization_id == ^organization_id and
                       m.role == :admin and is_nil(m.revoked_at)
                 )
               )
             ),
           {:ok, member} <- Repo.update(change(member, cancel_in_bulk: granted)),
           action =
             if(granted,
               do: "membership.bulk_cancellation_granted",
               else: "membership.bulk_cancellation_revoked"
             ),
           {:ok, _} <- Audit.record(actor, organization_id, action, member.id) do
        {:ok, member}
      end
    end)
  end

  def revoke_member(actor, organization_id, account_id) when is_integer(account_id) do
    result =
      Repo.transact(fn ->
        with {:ok, _} <- Organizations.lock(organization_id),
             {:ok, _} <- Access.authorize(actor, organization_id, :manage),
             :ok <- allow_revocation(actor, account_id),
             {:ok, membership} <- Access.found(active_membership(organization_id, account_id)),
             {:ok, membership} <-
               membership |> change(revoked_at: DateTime.utc_now()) |> Repo.update(),
             {:ok, _} <- Audit.record(actor, organization_id, "membership.revoked", membership.id) do
          revoke_pending_invitations(organization_id, account_id)
          {:ok, membership}
        end
      end)

    if match?({:ok, _}, result) do
      Phoenix.PubSub.broadcast(
        Ritmica.PubSub,
        Ritmica.Workplace.access_topic(account_id),
        :workplace_access_changed
      )
    end

    result
  end

  def revoke_invitation(actor, organization_id, invitation_id) when is_integer(invitation_id) do
    Repo.transact(fn ->
      with {:ok, _} <- Organizations.lock(organization_id),
           {:ok, invitation} <-
             Access.found(
               Repo.one(
                 from(i in Invitation,
                   where:
                     i.organization_id == ^organization_id and i.id == ^invitation_id and
                       is_nil(i.accepted_at) and is_nil(i.revoked_at)
                 )
               )
             ),
           :ok <- can_invite(actor, organization_id, invitation.role),
           {:ok, invitation} <-
             invitation |> change(revoked_at: DateTime.utc_now()) |> Repo.update(),
           {:ok, _} <- Audit.record(actor, organization_id, "invitation.revoked", invitation.id) do
        {:ok, invitation}
      end
    end)
  end

  defp can_invite(actor, organization_id, :owner) do
    case Access.operator(actor) do
      :ok -> :ok
      _ -> owner_permission(actor, organization_id)
    end
  end

  defp can_invite(actor, organization_id, _), do: owner_permission(actor, organization_id)

  defp owner_permission(actor, organization_id) do
    with {:ok, _} <- Access.authorize(actor, organization_id, :manage), do: :ok
  end

  defp validate_grants(_organization_id, :owner, []), do: :ok

  defp validate_grants(organization_id, role, [_ | _] = branch_ids) when role != :owner do
    ids = Enum.uniq(branch_ids)

    if Enum.all?(ids, &is_integer/1) and
         Repo.aggregate(
           from(b in Branch, where: b.organization_id == ^organization_id and b.id in ^ids),
           :count
         ) == length(ids) do
      :ok
    else
      {:error, :invalid_branch_grants}
    end
  end

  defp validate_grants(_, _, _), do: {:error, :invalid_branch_grants}

  defp active_membership(organization_id, account_id) do
    Repo.one(
      from(m in Membership,
        where:
          m.organization_id == ^organization_id and m.account_id == ^account_id and
            is_nil(m.revoked_at)
      )
    )
  end

  defp active_member_absent(organization_id, account_id) do
    if active_membership(organization_id, account_id), do: {:error, :already_member}, else: :ok
  end

  defp issue_invitation(actor, organization, account_id, role, branch_ids, opts) do
    organization_id = organization.id
    token = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

    invite = %Invitation{
      organization_id: organization_id,
      account_id: account_id,
      invited_by_id: actor,
      role: role,
      view_contacts: Keyword.get(opts, :view_contacts, false) == true,
      token_hash: hash(token),
      expires_at: DateTime.add(DateTime.utc_now(), @invitation_lifetime)
    }

    revoke_pending_invitations(organization_id, account_id)

    with {:ok, invite} <- Repo.insert(invite),
         {:ok, _} <- Audit.record(actor, organization_id, "invitation.issued", invite.id),
         {:ok, _} <- Workplace.invitation_recipient(invite, token, organization) do
      Repo.insert_all(
        "invitation_branches",
        Enum.map(
          branch_ids,
          &%{organization_id: organization_id, invitation_id: invite.id, branch_id: &1}
        )
      )

      {:ok, %{id: invite.id, token: token, expires_at: invite.expires_at}}
    end
  end

  defp revoke_pending_invitations(organization_id, account_id) do
    query =
      from(i in Invitation,
        where: i.organization_id == ^organization_id and i.account_id == ^account_id,
        where: is_nil(i.accepted_at) and is_nil(i.revoked_at)
      )

    Repo.update_all(query, set: [revoked_at: DateTime.utc_now()])
  end

  defp consume_invitation(invitation) do
    organization_id = invitation.organization_id
    account_id = invitation.account_id
    previous = Repo.get_by(Membership, organization_id: organization_id, account_id: account_id)
    membership = previous || %Membership{organization_id: organization_id, account_id: account_id}

    with {:ok, membership} <-
           membership
           |> change(
             role: invitation.role,
             view_contacts: invitation.view_contacts,
             manage_notifications: false,
             cancel_in_bulk: false,
             revoked_at: nil
           )
           |> Repo.insert_or_update(),
         {:ok, _} <- invitation |> change(accepted_at: DateTime.utc_now()) |> Repo.update(),
         {:ok, _} <-
           Audit.record(account_id, organization_id, "invitation.accepted", invitation.id) do
      replace_grants(membership, invitation)
      {:ok, membership}
    end
  end

  defp replace_grants(membership, invitation) do
    Repo.delete_all(
      from(g in "membership_branches",
        where:
          g.membership_id == ^membership.id and g.organization_id == ^membership.organization_id
      )
    )

    grants =
      from(g in "invitation_branches",
        where:
          g.invitation_id == ^invitation.id and g.organization_id == ^invitation.organization_id,
        select: %{
          organization_id: g.organization_id,
          membership_id: type(^membership.id, :integer),
          branch_id: g.branch_id
        }
      )

    Repo.insert_all("membership_branches", grants)
  end

  defp allow_revocation(actor, actor), do: {:error, :cannot_revoke_self}
  defp allow_revocation(_, _), do: :ok

  defp hash(token), do: :crypto.hash(:sha256, token)
end

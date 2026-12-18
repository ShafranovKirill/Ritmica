defmodule Ritmica.Identity do
  @moduledoc """
  Accounts and access grants. Account creation, operator provisioning and recorded
  logins are trusted integration or release-console operations.
  """
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, OrganizationStorage, Organizations, Repo, Workplace}
  alias Ritmica.Identity.{Account, Invitation, Membership}
  alias Ritmica.Organizations.{Branch, Organization}

  alias Ritmica.Permissions

  @invitation_lifetime 7 * 24 * 60 * 60

  def check_membership_revision(org, member) do
    case Repo.get_by(Membership, organization_id: org, id: member.id) do
      %{revoked_at: nil} = current -> Repo.check_revision(current, Repo.revision(member))
      _ -> {:error, :stale_editor}
    end
  end

  def create_account(attrs), do: %Account{} |> Account.changeset(attrs) |> Repo.insert()

  def account_name(account_id),
    do: Repo.one(from(a in Account, where: a.id == ^account_id, select: a.name))

  def workplace_profile(account_id, nil), do: %{name: account_name(account_id), photo: nil}

  def workplace_profile(account_id, organization_id) do
    Repo.one!(
      from(a in Account,
        left_join: p in Ritmica.Catalog.Performer,
        on:
          p.account_id == a.id and p.organization_id == ^organization_id and not p.archived and
            is_nil(p.dismissed_at),
        where: a.id == ^account_id,
        select: %{name: a.name, photo: p.thumbnail_data}
      )
    )
  end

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

  def team(actor, org) do
    Access.run(actor, org, :manage, fn _ ->
      members =
        Repo.all(
          from(m in Membership,
            join: a in Account,
            on: a.id == m.account_id,
            where:
              m.organization_id == ^org and (is_nil(m.revoked_at) or not is_nil(m.dismissed_at)),
            order_by: m.id,
            select: {m, a.name}
          )
        )

      grants =
        Repo.all(
          from(g in "membership_branches",
            where: g.organization_id == ^org,
            select: {g.membership_id, g.branch_id}
          )
        )
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

      {members, dismissed} =
        Enum.split_with(members, fn {member, _} -> is_nil(member.dismissed_at) end)

      invitation_grants =
        Repo.all(
          from(g in "invitation_branches",
            where: g.organization_id == ^org,
            select: {g.invitation_id, g.branch_id}
          )
        )
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

      {:ok,
       %{
         members: members,
         dismissed_members: dismissed,
         grants: grants,
         invitation_grants: invitation_grants,
         invitations: invitation_rows(org)
       }}
    end)
  end

  defp with_policy_admin(actor, org, fun) do
    operator =
      case Workplace.operator_visit(actor) do
        %{organization_id: ^org, operator_id: id} -> id
        _ -> actor
      end

    Access.run_operator(operator, fn ->
      Ritmica.OrganizationStorage.run(org, fn ->
        with {:ok, _} <- Organizations.lock(org), do: fun.()
      end)
    end)
  end

  @doc "Read-only comparison for active members. No names or account identifiers."
  def organization_permission_report(actor, org) do
    with_policy_admin(actor, org, fn ->
      policies = Repo.get!(Organization, org).role_policies

      rows =
        Repo.all(from(m in Membership, where: m.organization_id == ^org and is_nil(m.revoked_at)))
        |> Enum.frequencies_by(fn member ->
          legacy =
            member.role == :owner or
              (member.all_branches and member.role == :admin and
                 not Permissions.own_only?(%{member | role_policies: policies}) and
                 Permissions.checked?(Permissions.profile(member), policies, :network_catalog))

          before =
            if member.role == :owner,
              do: Permissions.organization_actions() ++ [:network_catalog],
              else: if(legacy, do: [:network_catalog], else: [])

          current =
            Enum.filter(
              Permissions.organization_actions() ++ [:network_catalog],
              &Permissions.allowed?(member, policies, &1)
            )

          %{
            role: Permissions.profile(member),
            all_branches: member.all_branches,
            before: before,
            current: current,
            gained: current -- before,
            lost: before -- current,
            review_catalog: legacy and member.role != :owner
          }
        end)
        |> Enum.map(fn {row, count} -> Map.put(row, :count, count) end)
        |> Enum.sort()

      {:ok, rows}
    end)
  end

  def role_settings(actor, org) do
    with_policy_admin(actor, org, fn ->
      organization = Repo.get!(Organization, org)

      {:ok,
       %{role_policies: organization.role_policies, role_revision: Repo.revision(organization)}}
    end)
  end

  def owner_invitation(actor, org) do
    Access.run_operator(actor, fn ->
      {:ok, Enum.find(invitation_rows(org), &(&1.role == :owner))}
    end)
  end

  def invite_first_owner(actor, org, address, name) do
    setup_first_owner(actor, org, fn -> invite_staff(actor, org, address, name, :owner, []) end)
  end

  def create_first_owner(actor, org, address, name, password) do
    setup_first_owner(actor, org, fn ->
      create_staff(actor, org, address, name, :owner, [], password, [])
    end)
  end

  defp setup_first_owner(actor, org, setup) do
    Access.run_operator(actor, fn ->
      with {:ok, _} <- Organizations.lock(org),
           false <-
             Repo.exists?(
               from(m in Membership,
                 where: m.organization_id == ^org and m.role == :owner and is_nil(m.revoked_at)
               )
             ),
           [] <- Enum.filter(invitation_rows(org), &(&1.role == :owner)) do
        setup.()
      else
        {:error, _} = error -> error
        _ -> {:error, :already_invited}
      end
    end)
  end

  def resend_owner_invitation(actor, org, id) when is_integer(id) do
    Access.run_operator(actor, fn ->
      with {:ok, organization} <- Organizations.lock(org),
           %Invitation{role: :owner, accepted_at: nil, revoked_at: nil} = invite <-
             Repo.get_by(Invitation, organization_id: org, id: id),
           :ok <- active_member_absent(org, invite.account_id) do
        issue_invitation(actor, organization, invite.account_id, :owner, [], [])
      else
        nil -> {:error, :not_found}
        %Invitation{} -> {:error, :stale_preview}
        error -> error
      end
    end)
  end

  def resend_owner_invitation(_, _, _), do: {:error, :not_found}

  def update_role(actor, org, role, policy, expected) do
    result =
      with_policy_admin(actor, org, fn ->
        organization = Repo.get!(Organization, org)
        key = to_string(role)
        base_role = Permissions.base_role(role)
        policy = preserve_scope(policy, organization.role_policies[key])

        with true <- Ritmica.Permissions.valid?(role, policy),
             :ok <- Repo.check_revision(organization, expected),
             {:ok, _} <-
               organization
               |> change(role_policies: Map.put(organization.role_policies, key, policy))
               |> Repo.update(),
             {:ok, _} <- Audit.record(actor, org, "role.permissions_updated", organization.id) do
          {:ok,
           Repo.all(
             from(m in Membership,
               where: m.organization_id == ^org and m.role == ^base_role and is_nil(m.revoked_at),
               select: m.account_id
             )
           )}
        else
          false -> {:error, :invalid_role}
          error -> error
        end
      end)

    with {:ok, accounts} <- result do
      Enum.each(
        accounts,
        &Phoenix.PubSub.broadcast(
          Ritmica.PubSub,
          Workplace.access_topic(&1),
          :workplace_access_changed
        )
      )

      {:ok, role}
    end
  end

  # Older callers submit permissions without an explicit change of data scope.
  defp preserve_scope(policy, %{"data_scope" => scope}) when is_map(policy),
    do: Map.put_new(policy, "data_scope", scope)

  defp preserve_scope(policy, _), do: policy

  def create_role(actor, org, name, base, policy, expected) do
    key = "custom-" <> Ecto.UUID.generate()
    save_custom_role(actor, org, key, name, {:new, base}, policy, expected)
  end

  def update_custom_role(actor, org, "custom-" <> _ = key, name, policy, expected),
    do: save_custom_role(actor, org, key, name, :existing, policy, expected)

  def update_custom_role(_, _, _, _, _, _), do: {:error, :invalid_role}

  defp save_custom_role(actor, org, key, name, source, policy, expected) do
    result =
      with_policy_admin(actor, org, fn ->
        organization = Repo.get!(Organization, org)
        policies = organization.role_policies

        with :ok <- Repo.check_revision(organization, expected),
             base <- custom_role_base(source, policies[key]),
             prior =
               if(source == :existing,
                 do: get_in(policies, [key, "permissions"]),
                 else: policies[to_string(base)]
               ),
             policy = preserve_scope(policy, prior),
             true <- Permissions.valid?(base, policy),
             {:ok, %{name: name}} <- validate_role_name(name, key, policies),
             definition = %{"name" => name, "base" => to_string(base), "permissions" => policy},
             {:ok, _} <-
               organization
               |> change(role_policies: Map.put(policies, key, definition))
               |> Repo.update(),
             action =
               if(source == :existing, do: "role.permissions_updated", else: "role.created"),
             {:ok, _} <- Audit.record(actor, org, action, org) do
          {:ok,
           Repo.all(
             from(m in Membership,
               where:
                 m.organization_id == ^org and m.custom_role == ^key and is_nil(m.revoked_at),
               select: m.account_id
             )
           )}
        else
          false -> {:error, :invalid_role}
          error -> error
        end
      end)

    with {:ok, accounts} <- result do
      Enum.each(
        accounts,
        &Phoenix.PubSub.broadcast(
          Ritmica.PubSub,
          Workplace.access_topic(&1),
          :workplace_access_changed
        )
      )

      {:ok, key}
    end
  end

  defp custom_role_base({:new, base}, nil), do: base

  defp custom_role_base(:existing, %{"base" => base}),
    do: Enum.find(Permissions.editable_roles(), &(to_string(&1) == base))

  defp custom_role_base(_, _), do: nil

  defp validate_role_name(name, key, policies) do
    existing = for {other, %{"name" => name}} <- policies, other != key, do: String.downcase(name)

    reserved =
      ~w(владелец администратор управляющий сотрудник исполнитель регистратор owner manager admin administrator reception performer platform_admin) ++
        [
          "владелец компании",
          "владелец организации",
          "администратор ritmica",
          "администратор платформы",
          "администратор (запись и клиенты)",
          "platform administrator",
          "administrator (bookings and clients)",
          "organization owner",
          "ritmica administrator",
          "координатор записи",
          "booking coordinator",
          "staff member"
        ]

    {%{}, %{name: :string}}
    |> cast(%{name: name}, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required(:name)
    |> validate_length(:name, max: 80)
    |> validate_change(:name, fn :name, value ->
      if String.downcase(value) in (existing ++ reserved),
        do: [name: "has already been taken"],
        else: []
    end)
    |> apply_action(:validate)
  end

  defp access_payment_scope(org, true) do
    if Ritmica.Blocks.enabled?(org, :payments), do: :ok, else: {:error, :block_disabled}
  end

  defp access_payment_scope(_, false), do: :ok

  def update_member_access(
        actor,
        org,
        id,
        branches,
        attrs,
        expected \\ :any,
        require_payments? \\ false
      ) do
    result =
      Access.run_locked(actor, org, :manage, "FOR NO KEY UPDATE", fn _ ->
        with {:ok, member} <-
               Access.found(Repo.get_by(Membership, organization_id: org, id: id)),
             true <- is_nil(member.revoked_at) and member.role in [:admin, :performer],
             :ok <- Repo.check_revision(member, expected),
             :ok <- access_payment_scope(org, require_payments?),
             profile_name = Map.get(attrs, "role", to_string(Permissions.profile(member))),
             policies = Repo.get!(Organization, org).role_policies,
             profile =
               Enum.find(Permissions.editable_roles(policies), &(to_string(&1) == profile_name)),
             true <- not is_nil(profile),
             role = Permissions.base_role(profile, policies),
             all? =
               Map.get(attrs, "all_branches", Map.get(attrs, :all_branches, member.all_branches)),
             :ok <- validate_scope(org, role, branches, all?),
             :ok <- validate_role_change(org, member, role, attrs),
             fields = Keyword.keys(Ritmica.Permissions.flags(role)),
             {:ok, member} <-
               member
               |> cast(
                 Map.drop(attrs, ["role", "performer_id", "all_branches", :all_branches]),
                 fields
               )
               |> reset_profile_flags(member, profile)
               |> reset_admin_flags(role)
               |> put_change(:custom_role, Permissions.custom_key(profile))
               |> put_change(:role_profile, Permissions.stored_profile(profile))
               |> put_change(:role, role)
               |> put_change(:all_branches, all?)
               |> put_change(:updated_at, DateTime.utc_now())
               |> Repo.update(),
             {:ok, _} <- Audit.record(actor, org, "membership.access_updated", id) do
          Repo.delete_all(
            from(g in "membership_branches",
              where: g.organization_id == ^org and g.membership_id == ^id
            )
          )

          Repo.insert_all(
            "membership_branches",
            Enum.map(Enum.uniq(branches), fn branch ->
              %{organization_id: org, membership_id: id, branch_id: branch}
            end)
          )

          {:ok, member}
        else
          false -> {:error, :forbidden}
          error -> error
        end
      end)

    case result do
      {:ok, member} ->
        Phoenix.PubSub.broadcast(
          Ritmica.PubSub,
          Workplace.access_topic(member.account_id),
          :workplace_access_changed
        )

      _ ->
        :ok
    end

    result
  end

  defp invitation_rows(org) do
    now = DateTime.utc_now()

    Repo.all(
      from(i in Invitation,
        join: a in Account,
        on: a.id == i.account_id,
        left_join: d in Ritmica.Mail.SystemDelivery,
        on: d.system_purpose == "workplace_invite" and d.system_key == fragment("?::text", i.id),
        where: i.organization_id == ^org and is_nil(i.revoked_at),
        order_by: [desc: i.id],
        select: %{
          id: i.id,
          role: i.role,
          role_profile: i.role_profile,
          custom_role: i.custom_role,
          performer_id: coalesce(i.studio_performer_id, i.performer_id),
          all_branches: i.all_branches,
          name: a.name,
          recipient: d.email_recipient,
          delivery: d.status,
          accepted: not is_nil(i.accepted_at),
          expired: i.expires_at <= ^now
        }
      )
    )
  end

  defp validate_invited_performer(_, _, _, nil), do: :ok

  defp validate_invited_performer(org, account, _role, id) when is_integer(id) do
    with {:ok, performer} <-
           Access.found(Repo.get_by(Ritmica.Catalog.Performer, organization_id: org, id: id)),
         true <- is_nil(performer.dismissed_at) and performer.account_id in [nil, account] do
      now = DateTime.utc_now()

      if Repo.exists?(
           from(i in Invitation,
             where:
               i.organization_id == ^org and
                 coalesce(i.studio_performer_id, i.performer_id) == ^id and
                 i.account_id != ^account and is_nil(i.accepted_at) and is_nil(i.revoked_at) and
                 i.expires_at > ^now
           )
         ),
         do: {:error, :performer_already_invited},
         else: :ok
    else
      false -> {:error, :performer_already_linked}
      error -> error
    end
  end

  defp validate_invited_performer(_, _, _, _), do: {:error, :invalid_invitation}

  defp link_invited_performer(_org, _account, _role, nil), do: :ok

  defp link_invited_performer(org, account, _role, id) when is_integer(id) do
    with {:ok, performer} <-
           Access.found(Repo.get_by(Ritmica.Catalog.Performer, organization_id: org, id: id)),
         true <- is_nil(performer.dismissed_at) and performer.account_id in [nil, account],
         {:ok, _} <-
           performer
           |> change(account_id: account)
           |> unique_constraint([:organization_id, :account_id])
           |> Repo.update() do
      :ok
    else
      false -> {:error, :performer_already_linked}
      error -> error
    end
  end

  defp link_invited_performer(_, _, _, _), do: {:error, :invalid_invitation}

  def invite(actor, organization_id, account_id, role, branch_ids \\ [], opts \\ [])

  def invite(actor, organization_id, account_id, role, branch_ids, opts)
      when is_integer(account_id) and is_list(branch_ids) do
    in_organization(organization_id, actor, fn ->
      with {:ok, organization} <- Organizations.lock(organization_id),
           :ok <- can_invite(actor, organization_id, role),
           {:ok, base} <- assignment_base(organization, role),
           {:ok, _} <- Access.found(Repo.get(Account, account_id)),
           :ok <-
             validate_scope(
               organization_id,
               base,
               branch_ids,
               Keyword.get(opts, :all_branches, false)
             ),
           :ok <- active_member_absent(organization_id, account_id),
           :ok <-
             validate_invited_performer(organization_id, account_id, base, opts[:performer_id]) do
        issue_invitation(actor, organization, account_id, role, Enum.uniq(branch_ids), opts)
      end
    end)
  end

  def invite(_, _, _, _, _, _), do: {:error, :invalid_invitation}

  def invite_staff(actor, org, address, name, role, branch_ids, opts \\ [])
      when is_list(branch_ids) do
    in_organization(org, actor, fn ->
      with {:ok, organization} <- Organizations.lock(org),
           :ok <- can_invite(actor, org, role),
           {:ok, base} <- assignment_base(organization, role),
           :ok <- validate_scope(org, base, branch_ids, Keyword.get(opts, :all_branches, false)),
           {:ok, account_id} <- Workplace.find_or_provision(address, name),
           {:ok, invitation} <- invite(actor, org, account_id, role, branch_ids, opts) do
        {:ok, Map.put(invitation, :account_id, account_id)}
      end
    end)
  end

  def create_staff(actor, org, email, name, role, branches, password, opts) do
    in_organization(org, actor, fn ->
      with {:ok, organization} <- Organizations.lock(org),
           :ok <- can_invite(actor, org, role),
           {:ok, base} <- assignment_base(organization, role),
           :ok <- validate_scope(org, base, branches, Keyword.get(opts, :all_branches, false)),
           {:ok, account} <- create_account(%{name: name}),
           {:ok, _} <- Workplace.provision_staff_password(account.id, org, email, password),
           :ok <- validate_invited_performer(org, account.id, base, opts[:performer_id]),
           :ok <- link_invited_performer(org, account.id, base, opts[:performer_id]),
           {:ok, member} <-
             Repo.insert(%Membership{
               organization_id: org,
               account_id: account.id,
               role: base,
               custom_role: Permissions.custom_key(role),
               role_profile: Permissions.stored_profile(role),
               all_branches: Keyword.get(opts, :all_branches, false)
             }),
           {:ok, _} <- Audit.record(actor, org, "membership.created", member.id) do
        Repo.insert_all(
          "membership_branches",
          Enum.map(
            Enum.uniq(branches),
            &%{organization_id: org, membership_id: member.id, branch_id: &1}
          )
        )

        {:ok, member}
      end
    end)
  end

  def invitation_details(actor, token) when is_binary(token) and byte_size(token) == 43 do
    with %Invitation{} = invitation <- Repo.get_by(Invitation, token_hash: hash(token)),
         {:ok, state} <- invitation_state(actor, invitation),
         %Organization{} = org <- Repo.get(Organization, invitation.organization_id) do
      OrganizationStorage.run(org.id, fn ->
        branches =
          Repo.all(
            from(g in "invitation_branches",
              join: b in Branch,
              on: b.id == g.branch_id and b.organization_id == g.organization_id,
              where: g.invitation_id == ^invitation.id and g.organization_id == ^org.id,
              order_by: b.id,
              select: b.name
            )
          )

        {:ok,
         %{
           org: org.name,
           id: org.id,
           role: Permissions.profile(invitation),
           role_name: Permissions.custom_name(Permissions.profile(invitation), org.role_policies),
           branches: branches,
           state: state
         }}
      end)
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_invitation}
    end
  end

  def invitation_details(_, _), do: {:error, :invalid_invitation}

  defp invitation_state(actor, %{account_id: account})
       when not is_nil(actor) and actor != account,
       do: {:error, :wrong_account}

  defp invitation_state(_, %{revoked_at: revoked}) when not is_nil(revoked),
    do: {:error, :revoked}

  defp invitation_state(actor, %{accepted_at: accepted, organization_id: org})
       when not is_nil(accepted) do
    if actor && active_membership(org, actor),
      do: {:ok, :accepted},
      else: {:error, :invalid_invitation}
  end

  defp invitation_state(_, invitation) do
    if DateTime.compare(invitation.expires_at, DateTime.utc_now()) == :gt,
      do: {:ok, :pending},
      else: {:error, :expired}
  end

  def accept_invitation(actor, token)
      when is_integer(actor) and is_binary(token) and byte_size(token) == 43 do
    query = from(i in Invitation, where: i.token_hash == ^hash(token) and i.account_id == ^actor)

    case Repo.one(select(query, [i], i.organization_id)) do
      nil -> {:error, :invalid_invitation}
      org -> accept_for_organization(actor, org, query)
    end
  end

  def accept_invitation(_, _), do: {:error, :invalid_invitation}

  defp accept_for_organization(actor, organization_id, query) do
    in_organization(organization_id, actor, fn ->
      with {:ok, organization} <- Organizations.lock(organization_id),
           %Invitation{accepted_at: nil, revoked_at: nil} = invitation <- Repo.one(query),
           {:ok, base} <- assignment_base(organization, Permissions.profile(invitation)),
           true <- base == invitation.role,
           :gt <- DateTime.compare(invitation.expires_at, DateTime.utc_now()),
           :ok <- active_member_absent(organization_id, actor) do
        case Repo.one(
               from(c in Workplace.Credential, where: c.account_id == ^actor, lock: "FOR UPDATE")
             ) do
          %Workplace.Credential{provisioning_org_id: origin}
          when not is_nil(origin) and origin != organization_id ->
            if invitation.role != :owner and
                 owns_organizations?(invitation.invited_by_id, [origin, organization_id]) do
              consume_invitation(invitation)
            else
              {:error, :email_verification_required}
            end

          _ ->
            consume_invitation(invitation)
        end
      else
        {:error, :already_member} = error -> error
        _ -> {:error, :invalid_invitation}
      end
    end)
  end

  @doc false
  def owns_organizations?(actor, ids) do
    ids = Enum.uniq(ids)

    owned =
      Repo.all(
        from(m in Membership,
          where:
            m.account_id == ^actor and m.organization_id in ^ids and m.role == :owner and
              is_nil(m.revoked_at),
          order_by: m.organization_id,
          select: m.organization_id,
          lock: "FOR SHARE"
        )
      )

    length(owned) == length(ids)
  end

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

  defdelegate dismiss_staff(actor, org, target), to: Ritmica.Identity.StaffDismissal, as: :run

  def revoke_member(actor, organization_id, account_id) when is_integer(account_id) do
    result =
      in_organization(organization_id, actor, fn ->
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
    in_organization(organization_id, actor, fn ->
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

  defp assignment_base(organization, profile) do
    case Permissions.base_role(profile, organization.role_policies) do
      nil -> {:error, :invalid_role}
      base -> {:ok, base}
    end
  end

  defp can_invite(actor, organization_id, :owner) do
    case Access.operator(actor) do
      :ok -> :ok
      _ -> owner_permission(actor, organization_id)
    end
  end

  defp can_invite(actor, organization_id, _) do
    with :ok <- owner_permission(actor, organization_id) do
      if Repo.get!(Organization, organization_id).mode == :master and
           Organizations.OwnerSetup.managed?(organization_id),
         do: {:error, :mode_restricted},
         else: :ok
    end
  end

  defp owner_permission(actor, organization_id) do
    with {:ok, _} <- Access.authorize(actor, organization_id, :manage), do: :ok
  end

  defp reset_profile_flags(changeset, member, profile) do
    if Permissions.profile(member) == profile,
      do: changeset,
      else:
        change(changeset,
          view_contacts: false,
          manage_notifications: false,
          refund_payments: false,
          cancel_in_bulk: false
        )
  end

  defp reset_admin_flags(changeset, :performer),
    do:
      change(changeset,
        manage_notifications: false,
        refund_payments: false,
        cancel_in_bulk: false
      )

  defp reset_admin_flags(changeset, _), do: changeset

  defp validate_role_change(_, %{role: role}, role, _), do: :ok
  defp validate_role_change(_, _, :admin, _), do: :ok

  defp validate_role_change(org, member, :performer, %{"performer_id" => id})
       when is_integer(id) do
    with :ok <- validate_invited_performer(org, member.account_id, :performer, id),
         do: link_invited_performer(org, member.account_id, :performer, id)
  end

  defp validate_role_change(_, _, _, _), do: {:error, {:invalid_field, :performer_id}}

  defp validate_scope(_, role, [], true) when role in [:admin, :reception, :performer], do: :ok
  defp validate_scope(org, role, ids, false), do: validate_grants(org, role, ids)
  defp validate_scope(_, _, _, _), do: {:error, :invalid_branch_grants}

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
      all_branches: Keyword.get(opts, :all_branches, false),
      performer_id: if(is_nil(Repo.studio_id()), do: opts[:performer_id]),
      studio_performer_id: if(Repo.studio_id(), do: opts[:performer_id]),
      role: Permissions.base_role(role, organization.role_policies),
      custom_role: Permissions.custom_key(role),
      role_profile: Permissions.stored_profile(role),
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

  @doc false
  def revoke_pending_invitations(organization_id, account_id) do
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

    with :ok <-
           link_invited_performer(
             organization_id,
             account_id,
             invitation.role,
             invitation.studio_performer_id || invitation.performer_id
           ),
         {:ok, membership} <-
           membership
           |> change(
             role: invitation.role,
             role_profile: invitation.role_profile,
             custom_role: invitation.custom_role,
             all_branches: invitation.all_branches,
             refund_payments: false,
             view_contacts: invitation.view_contacts,
             manage_notifications: false,
             cancel_in_bulk: false,
             revoked_at: nil,
             dismissed_at: nil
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

  defp in_organization(org, actor, callback) do
    OrganizationStorage.run(org, fn -> Audit.with_source(:account, actor, callback) end)
  end

  defp hash(token), do: :crypto.hash(:sha256, token)
end

defmodule Ritmica.Identity.Team do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Identity.{Account, Invitation, Membership}

  def team(actor, org), do: read(actor, org, :editor)
  def directory(actor, org), do: read(actor, org, :directory)

  defp read(actor, org, mode) do
    read = fn _ ->
      fields =
        if mode == :directory,
          do: [:id, :account_id, :role, :role_profile, :custom_role, :all_branches, :dismissed_at],
          else: Membership.__schema__(:fields)

      members =
        Repo.all(
          from(m in Membership,
            join: a in Account,
            on: a.id == m.account_id,
            where:
              m.organization_id == ^org and (is_nil(m.revoked_at) or not is_nil(m.dismissed_at)),
            order_by: m.id,
            select: {struct(m, ^fields), a.name}
          )
        )

      {grants, invitation_grants} = grants(org)

      {members, dismissed} =
        Enum.split_with(members, fn {member, _} -> is_nil(member.dismissed_at) end)

      invites = if(mode == :directory, do: directory_invites(org), else: invitation_rows(org))

      with :ok <- check_team(org, members ++ dismissed, invites, grants, invitation_grants) do
        {:ok,
         %{
           members: members,
           dismissed_members: dismissed,
           grants: grants,
           invitation_grants: invitation_grants,
           invitations: invites
         }}
      end
    end

    if Ritmica.RelationRead.enabled?(:d) do
      Access.read_team(actor, org, read)
    else
      Access.run(actor, org, :manage, read)
    end
  end

  defp grants(org) do
    members = from(g in "membership_branches", where: g.organization_id == ^org)
    invitations = from(g in "invitation_branches", where: g.organization_id == ^org)

    if Ritmica.RelationRead.enabled?(:d) do
      # Keep the two namespaces distinct even when their numeric IDs coincide.
      direct = select(members, [g], {type(^true, :boolean), g.membership_id, g.branch_id})
      pending = select(invitations, [g], {type(^false, :boolean), g.invitation_id, g.branch_id})

      union_all(direct, ^pending)
      |> Repo.all()
      |> Enum.reverse()
      |> Enum.reduce({%{}, %{}}, fn
        {true, id, branch}, {current, pending} ->
          {Map.update(current, id, [branch], &[branch | &1]), pending}

        {false, id, branch}, {current, pending} ->
          {current, Map.update(pending, id, [branch], &[branch | &1])}
      end)
    else
      member_rows = Repo.all(select(members, [g], {g.membership_id, g.branch_id}))
      invite_rows = Repo.all(select(invitations, [g], {g.invitation_id, g.branch_id}))

      {Enum.group_by(member_rows, &elem(&1, 0), &elem(&1, 1)),
       Enum.group_by(invite_rows, &elem(&1, 0), &elem(&1, 1))}
    end
  end

  defp check_team(org, staff, invites, grants, invitation_grants) do
    if Ritmica.RelationRead.enabled?(:d) do
      dir = Ritmica.Identity.RelationDirectory
      members = Enum.map(staff, &elem(&1, 0))

      with :ok <-
             Ritmica.RelationRead.references(
               dir,
               {:identity, :team_members},
               {:company, org},
               :membership,
               members,
               [:all_branches]
             ),
           :ok <-
             Ritmica.RelationRead.references(
               dir,
               {:identity, :team_invitations},
               {:company, org},
               :invitation,
               invites,
               [:all_branches]
             ),
           :ok <- check_grants(:member_grants, :membership, members, grants) do
        check_grants(:invite_grants, :invitation, invites, invitation_grants)
      end
    else
      :ok
    end
  end

  defp check_grants(key, type, rows, grants) do
    # Include empty sources as well as grants retained for inactive records.
    empty = Map.new(rows, &{{type, &1.id}, []})

    groups =
      Enum.reduce(grants, empty, fn {id, locations}, acc ->
        Map.put(acc, {type, id}, Enum.map(locations, &{:location, &1}))
      end)

    Ritmica.RelationRead.groups(Ritmica.Identity.RelationDirectory, {:identity, key}, groups)
  end

  defp invitations(org) do
    now = DateTime.utc_now()

    from(i in Invitation,
      join: a in Account,
      on: a.id == i.account_id,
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
        accepted: not is_nil(i.accepted_at),
        expired: i.expires_at <= ^now
      }
    )
  end

  defp directory_invites(org),
    do: Repo.all(from(i in invitations(org), where: is_nil(i.accepted_at)))

  def invitation_rows(org) do
    Repo.all(
      from(i in invitations(org),
        left_join: d in Ritmica.Identity.Sources.InviteDelivery,
        on: d.system_purpose == "workplace_invite" and d.system_key == fragment("?::text", i.id),
        select_merge: %{recipient: d.email_recipient, delivery: d.status}
      )
    )
  end
end

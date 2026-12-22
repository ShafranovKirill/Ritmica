defmodule Ritmica.Identity.Team do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Identity.{Account, Invitation, Membership}

  def team(actor, org), do: read(actor, org, :editor)
  def directory(actor, org), do: read(actor, org, :directory)

  defp read(actor, org, mode) do
    Access.run(actor, org, :manage, fn _ ->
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
         invitations:
           if(mode == :directory, do: directory_invites(org), else: invitation_rows(org))
       }}
    end)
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

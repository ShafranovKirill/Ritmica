defmodule Ritmica.TeamDirectory do
  @moduledoc "Operations combines the authorized Identity and Catalog directories before loading photos."
  alias Ritmica.{Catalog, Identity, Permissions}

  def load(actor, org, branches, filters) do
    with {:ok, data} <- candidates(actor, org, :directory) do
      visible = data |> Map.put(:branches, branches) |> rows() |> visible_rows(filters)
      ids = for %{kind: :performer, id: id} <- visible, do: id

      with {:ok, details} <- Catalog.team_details(actor, org, ids) do
        result =
          Enum.map(visible, fn
            %{kind: :performer, id: id} = row -> Map.merge(row, Map.get(details, id, %{}))
            row -> row
          end)

        {:ok, %{team_rows: result, standalone_invites: data.standalone_invites}}
      end
    end
  end

  def editor(actor, org), do: candidates(actor, org, :editor)

  defp people(actor, org, :editor),
    do: Catalog.list_performers(actor, org, include_dismissed: true)

  defp people(actor, org, :directory), do: Catalog.team_candidates(actor, org)

  defp candidates(actor, org, mode) do
    with {:ok, team} <-
           if(mode == :editor,
             do: Identity.team(actor, org),
             else: Identity.team_directory(actor, org)
           ),
         {:ok, performers} <- people(actor, org, mode),
         {:ok, assignments} <- Catalog.performer_assignments(actor, org) do
      linked = MapSet.new(performers, & &1.account_id)
      active_links = performers |> Enum.reject(& &1.dismissed_at) |> MapSet.new(& &1.account_id)

      {:ok,
       %{
         grants: team.grants,
         invitation_grants: team.invitation_grants,
         dismissed_standalone:
           Enum.reject(team.dismissed_members, fn {member, _} ->
             MapSet.member?(linked, member.account_id)
           end),
         dismissed_by_account:
           Map.new(team.dismissed_members, fn {member, _} -> {member.account_id, member} end),
         standalone_members:
           Enum.reject(team.members, fn {member, _} ->
             MapSet.member?(active_links, member.account_id)
           end),
         standalone_invites:
           Enum.filter(team.invitations, &(!&1.accepted and is_nil(&1.performer_id))),
         pending_by_performer:
           team.invitations
           |> Enum.reject(&(&1.accepted or &1.expired))
           |> Map.new(&{&1.performer_id, &1}),
         performers: performers,
         assignments: assignments,
         members_by_account:
           Map.new(team.members, fn {member, _} -> {member.account_id, member} end)
       }}
    end
  end

  defp rows(data) do
    branch_names = Map.new(data.branches, &{&1.id, &1.name})
    all_ids = Map.keys(branch_names)

    performers =
      for p <- data.performers do
        member =
          if p.dismissed_at,
            do: data.dismissed_by_account[p.account_id],
            else: data.members_by_account[p.account_id]

        invite = if !member, do: data.pending_by_performer[p.id]

        row(
          :performer,
          p,
          p.name,
          Map.get(p, :dismissed_at) != nil,
          member || invite,
          data.assignments[p.id] || [],
          branch_names,
          invite
        )
      end

    members =
      for {member, name} <- data.standalone_members ++ data.dismissed_standalone do
        branches =
          if member.role == :owner || member.all_branches,
            do: all_ids,
            else: data.grants[member.id] || []

        row(
          :member,
          member,
          name,
          Map.get(member, :dismissed_at) != nil,
          member,
          branches,
          branch_names,
          nil
        )
      end

    invites =
      for invite <- data.standalone_invites do
        branches =
          if invite.role == :owner || invite.all_branches,
            do: all_ids,
            else: data.invitation_grants[invite.id] || []

        row(:invite, invite, invite.name, false, invite, branches, branch_names, invite)
      end

    performers ++ members ++ invites
  end

  defp row(kind, record, name, dismissed?, access, branches, names, invite) do
    role = if access, do: Permissions.profile(access), else: :none

    %{
      kind: kind,
      id: record.id,
      name: name,
      photo: Map.get(record, :thumbnail_data),
      position: Map.get(record, :position),
      role: role,
      invite: invite,
      branches: branches,
      branch_labels: names |> Map.take(branches) |> Enum.sort_by(fn {id, name} -> {name, id} end),
      dismissed?: dismissed?
    }
  end

  defp visible_rows(rows, filters) do
    branch = filters.branch_id
    query = filters["team_q"] |> String.trim() |> String.downcase()

    rows
    |> Enum.filter(fn row ->
      String.contains?(String.downcase(row.name), query) and
        (filters["team_role"] == "" or filters["team_role"] == to_string(row.role)) and
        (is_nil(branch) or branch in row.branches) and
        (filters["team_status"] == "all" or
           row.dismissed? == (filters["team_status"] == "dismissed"))
    end)
    |> Enum.sort_by(&{String.downcase(&1.name), &1.kind, &1.id})
  end
end

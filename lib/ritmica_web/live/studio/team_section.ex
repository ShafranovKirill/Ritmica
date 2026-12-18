defmodule RitmicaWeb.StudioLive.TeamSection do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.StudioLive.Editor, only: [editor: 1]

  import RitmicaWeb.AdminFields, only: [id: 1]
  import RitmicaWeb.WorkplaceLayout, only: [role_label: 2]

  alias Ritmica.{Catalog, Identity, Permissions}
  alias RitmicaWeb.{NetworkWorkspace, StudioNavigation}

  embed_templates("team_section.html")

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:context, :map, required: true)

  def section(assigns) do
    rows = rows(assigns.data)
    filters = filters(assigns.params, assigns.data.org.role_policies)

    assigns
    |> assign(
      rows: visible_rows(rows, filters),
      filters: filters,
      can_open_roles:
        StudioNavigation.allowed_section?(assigns.data.org, "team/roles", :network_roles),
      can_open_branches:
        StudioNavigation.allowed_section?(assigns.data.org, "branches", :settings)
    )
    |> team_section()
  end

  def filters(params, policies) do
    roles = Enum.map([:owner, :none | Permissions.editable_roles(policies)], &to_string/1)

    %{
      "team_role" => choice(params["team_role"], roles, ""),
      "team_branch" =>
        case id(params["team_branch"]) do
          nil -> ""
          n -> to_string(n)
        end,
      "team_q" =>
        if(is_binary(params["team_q"]), do: String.slice(params["team_q"], 0, 160), else: ""),
      "team_status" => choice(params["team_status"], ~w(active dismissed all), "active")
    }
  end

  defp choice(value, options, default), do: if(value in options, do: value, else: default)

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

    Enum.map(performers ++ members ++ invites, fn row ->
      label =
        if row.role == :none,
          do: gettext("Без доступа"),
          else: role_label(row.role, data.org.role_policies)

      Map.put(row, :role_label, label)
    end)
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
    branch = id(filters["team_branch"])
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

  defp role_path(data, role, params) do
    branch = NetworkWorkspace.return_context(data.branch, params)

    if role == :owner do
      NetworkWorkspace.path(data.org.id, "team/roles", branch) <> "#role-owner"
    else
      NetworkWorkspace.path(data.org.id, "team/roles", branch, %{"edit_role" => role})
    end
  end

  defp profile_path(data, row, params, extra \\ %{}) do
    path = if row.kind == :member, do: "team/members/#{row.id}", else: "team/#{row.id}"

    NetworkWorkspace.path(
      data.org.id,
      path,
      NetworkWorkspace.return_context(data.branch, params),
      Map.merge(Map.take(params, ~w(team_q team_role team_branch team_status)), extra)
    )
  end

  def conflict_path(org, %{type: :visit, id: id}, day),
    do: RitmicaWeb.JournalPaths.visit_path(org, id, %{"day" => day})

  def conflict_path(org, %{type: :session, branch_id: branch, id: id}, day),
    do: RitmicaWeb.GroupNavigation.session_path(org, branch, id, %{"day" => day})

  def conflict_path(org, %{branch_id: branch}, day),
    do: RitmicaWeb.JournalPaths.journal_path(org, branch, %{"day" => day})

  def conflict_kind(:visit), do: gettext("Визит")
  def conflict_kind(:session), do: gettext("Занятие")
  def conflict_kind(:reservation), do: gettext("Бронь")

  embed_templates("roles.html")

  defp role_description(:owner), do: gettext("Полный доступ к компании и управлению правами.")
  defp role_description(:admin), do: gettext("Управление работой назначенных локаций.")

  defp role_description(:reception),
    do: gettext("Профиль администратора для работы с клиентами, записями и расписанием.")

  defp role_description(:performer), do: gettext("Работа со своими визитами и занятиями.")

  defp role_template(value) do
    Enum.find(Permissions.editable_roles(), &(to_string(&1) == value))
  end

  defp role_form_checked?(values, role, policies, key) do
    if values["policy_for"] == to_string(role),
      do: values[to_string(key)] == "true",
      else: Permissions.checked?(role, policies, key)
  end

  defp form_scope(role, policies, values) do
    if Permissions.base_role(role, policies) == :performer do
      "own"
    else
      if values["policy_for"] == to_string(role),
        do: Map.get(values, "data_scope", Permissions.data_scope(role, policies)),
        else: Permissions.data_scope(role, policies)
    end
  end

  defp save_role(actor, org, role, params) do
    template = if role == :new, do: role_template(params["base"]), else: role
    policies = org.role_policies

    if template do
      base = Permissions.base_role(template, policies)

      scope = form_scope(template, policies, params)

      policy =
        for {_title, items} <- Permissions.scope_actions(base, scope),
            {key, _} <- items,
            into: %{"data_scope" => scope},
            do: {to_string(key), role_form_checked?(params, template, policies, key)}

      cond do
        role == :new ->
          Identity.create_role(
            actor,
            org.id,
            params["name"],
            template,
            policy,
            params["revision"]
          )

        is_binary(role) ->
          Identity.update_custom_role(
            actor,
            org.id,
            role,
            params["name"],
            policy,
            params["revision"]
          )

        true ->
          Identity.update_role(actor, org.id, role, policy, params["revision"])
      end
    else
      {:error, :invalid_role}
    end
  end

  def load(actor, org) do
    with {:ok, team} <- Identity.team(actor, org),
         {:ok, performers} <- Catalog.list_performers(actor, org, include_dismissed: true),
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

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:action, :string, required: true)
  attr(:item, :any, required: true)
  attr(:label, :string, default: nil)

  defp dialog_link(assigns) do
    ~H"""
    <RitmicaWeb.DataTable.action id={@action <> "-" <> to_string(@item)} patch={StudioNavigation.dialog_path(@data,@params,@action,@item)} aria-haspopup="dialog" icon={if @action == "edit_role", do: "pencil", else: "x"} label={@label || gettext("Изменить")} />
    """
  end

  def revoke_access(assigns) do
    ~H"""
    <.editor :if={@member.account_id != @context.actor} :let={_} id={"revoke-member-#{@member.id}"} context={@context} track_changes={false} danger save={fn _,org -> Identity.revoke_member(@context.actor,org.id,@member.account_id) end} button={gettext("Отозвать доступ")}>
      <p>{gettext("Отзыв закроет сотруднику доступ к компании.")}</p>
    </.editor>
    """
  end
end

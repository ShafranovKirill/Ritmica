defmodule RitmicaWeb.StudioLive.TeamSection do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.StudioLive.Editor, only: [editor: 1]

  import RitmicaWeb.AdminFields, only: [id: 1]
  import RitmicaWeb.WorkplaceLayout, only: [role_label: 2]

  alias Ritmica.{Identity, Permissions}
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
      rows: rows,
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
    Enum.map(data.team_rows, fn row ->
      label =
        if row.role == :none,
          do: gettext("Без доступа"),
          else: role_label(row.role, data.org.role_policies)

      Map.put(row, :role_label, label)
    end)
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
      params
      |> Map.take(~w(team_q team_role team_branch team_status via))
      |> Map.merge(RitmicaWeb.PublicationNavigation.booking_return_params(params))
      |> Map.merge(extra)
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

  def load(actor, org, branches, params) do
    filters = filters(params, org.role_policies)

    with {:ok, rows} <-
           Ritmica.TeamDirectory.load(
             actor,
             org.id,
             branches,
             Map.put(filters, :branch_id, id(filters["team_branch"]))
           ),
         {:ok, editor} <-
           if(params["add_performer"] == "1" or not is_nil(params["revoke_invite"]),
             do: Ritmica.TeamDirectory.editor(actor, org.id),
             else: {:ok, %{}}
           ) do
      {:ok, Map.merge(rows, editor)}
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

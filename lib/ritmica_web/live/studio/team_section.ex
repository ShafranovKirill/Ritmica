defmodule RitmicaWeb.StudioLive.TeamSection do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.StudioLive.Editor, only: [editor: 1, value: 3]

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1, id: 1]
  import RitmicaWeb.WorkplaceLayout, only: [role_label: 1]

  alias Ritmica.{Catalog, Identity, Permissions, Repo}
  alias Ritmica.Catalog.Performer
  alias RitmicaWeb.{NetworkWorkspace, StudioLive}
  alias StudioLive.AssignmentEditor

  embed_templates("team_section.html")

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:context, :map, required: true)
  def section(assigns), do: team_section(assigns)

  embed_templates("roles.html")
  embed_templates("member_access.html")

  defp scope_all?(params), do: params["scope"] == "organization"

  defp save_role(actor, org, role, params) do
    policy =
      for {_title, items} <- Permissions.groups(role),
          {key, _} <- items,
          into: %{},
          do: {to_string(key), params[to_string(key)] == "true"}

    Identity.update_role(actor, org.id, role, policy, params["revision"])
  end

  def load(actor, org) do
    with {:ok, team} <- Identity.team(actor, org),
         {:ok, performers} <- Catalog.list_performers(actor, org, with_photos: true),
         {:ok, assignments} <- Catalog.performer_assignments(actor, org) do
      linked = MapSet.new(performers, & &1.account_id)

      {:ok,
       %{
         grants: team.grants,
         standalone_members:
           Enum.reject(team.members, fn {member, _} ->
             MapSet.member?(linked, member.account_id)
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

  defp save_staff(actor, org, params) do
    role =
      Enum.find([:owner | Permissions.editable_roles()], &(Atom.to_string(&1) == params["role"]))

    performer = id(params["performer_id"])
    branches = if role == :owner or scope_all?(params), do: [], else: branch_ids(params)
    opts = [performer_id: performer, all_branches: role != :owner and scope_all?(params)]

    cond do
      is_nil(role) ->
        {:error, :invalid_invitation}

      role == :performer and is_nil(performer) ->
        {:error, {:invalid_field, :performer_id}}

      true ->
        Identity.invite_staff(actor, org, params["email"], params["name"], role, branches, opts)
    end
  end

  defp save_access(actor, organization, member, params) do
    attrs = %{
      "role" => params["role"],
      "performer_id" => id(params["performer_id"]),
      "all_branches" => scope_all?(params)
    }

    Identity.update_member_access(
      actor,
      organization.id,
      member.id,
      if(scope_all?(params), do: [], else: branch_ids(params)),
      attrs,
      params["revision"]
    )
  end

  defp branch_ids(%{"branch_ids" => ids}) when is_list(ids),
    do: ids |> Enum.reject(&(&1 == "")) |> Enum.map(&id/1)

  defp branch_ids(_), do: []

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:action, :string, required: true)
  attr(:item, :any, required: true)
  attr(:label, :string, default: nil)

  defp dialog_link(assigns) do
    ~H"""
    <.link id={@action <> "-" <> to_string(@item)} patch={StudioLive.dialog_path(@data,@params,@action,@item)} aria-haspopup="dialog" class="work-button work-outline">{@label || gettext("Изменить")}</.link>
    """
  end

  attr(:id, :string, required: true)
  attr(:values, :map, required: true)
  attr(:branches, :list, required: true)
  attr(:all, :boolean, default: false)
  attr(:grants, :list, default: [])

  defp scope_fields(assigns) do
    ~H"""
    <% scope = @values["scope"] || if(@all, do: "organization", else: "branches") %>
    <.field id={@id} name="scope" type="select" label={gettext("Область роли")} value={scope} options={[{gettext("Выбранные филиалы"),"branches"},{gettext("Вся организация"),"organization"}]}/>
    <fieldset :if={scope == "branches"} class="admin-options">
      <legend>{gettext("Филиалы")}</legend>
      <input type="hidden" name="branch_ids[]" value="" />
      <SaladUI.Label.label :for={branch <- @branches}><RitmicaWeb.WorkplaceControls.checkbox name="branch_ids[]" value={branch.id} checked={to_string(branch.id) in selected_branches(@values,@grants)}/> {branch.name}</SaladUI.Label.label>
    </fieldset>
    """
  end

  defp row_name(rows, id), do: Enum.find_value(rows, "—", &if(&1.id == id, do: &1.name))

  defp selected_branches(values, fallback),
    do: Enum.map(selected(values, "branch_ids", fallback), &to_string/1)

  defp selected(values, key, fallback), do: Map.get(values, key, fallback)

  defp save_performer(actor, org, params) do
    Catalog.create_performer(actor, org, Map.take(params, ["name"]))
  end
end

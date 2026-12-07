defmodule RitmicaWeb.StudioLive.TeamSection do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.StudioLive.Editor, only: [editor: 1]

  import RitmicaWeb.AdminFields, only: [id: 1]
  import RitmicaWeb.WorkplaceLayout, only: [role_label: 1]

  alias Ritmica.{Catalog, Identity, Permissions}
  alias RitmicaWeb.{NetworkWorkspace, StudioLive}

  embed_templates("team_section.html")

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:context, :map, required: true)
  def section(assigns), do: team_section(assigns)

  embed_templates("roles.html")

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
         {:ok, performers} <- Catalog.list_performers(actor, org),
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

  defp revoke_access(assigns) do
    ~H"""
    <.editor :if={@member.account_id != @context.actor} :let={_} id={"revoke-member-#{@member.id}"} context={@context} track_changes={false} danger save={fn _,org -> Identity.revoke_member(@context.actor,org.id,@member.account_id) end} button={gettext("Отозвать доступ")}>
      <p>{gettext("Отзыв закроет сотруднику доступ к организации.")}</p>
    </.editor>
    """
  end

  defp row_name(rows, id), do: Enum.find_value(rows, "—", &if(&1.id == id, do: &1.name))
end

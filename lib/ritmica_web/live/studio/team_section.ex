defmodule RitmicaWeb.StudioLive.TeamSection do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.StudioLive.Editor, only: [editor: 1, value: 3]

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1, id: 1]
  import RitmicaWeb.WorkplaceLayout, only: [role_label: 1]

  alias Ritmica.{Catalog, Identity, Repo}
  alias Ritmica.Catalog.Performer
  alias RitmicaWeb.{NetworkWorkspace, StudioLive}
  alias StudioLive.AssignmentEditor

  embed_templates("team_section.html")

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:context, :map, required: true)
  def section(assigns), do: team_section(assigns)

  defp localized_permissions(),
    do: [
      {"view_contacts", gettext("Просматривать контакты")},
      {"manage_notifications", gettext("Настраивать служебные уведомления")},
      {"refund_payments", gettext("Оформлять ручные возвраты")},
      {"cancel_in_bulk", gettext("Снимать занятые смены и отменять занятия целиком")}
    ]

  def load(actor, org) do
    with {:ok, team} <- Identity.team(actor, org),
         {:ok, performers} <- Catalog.list_performers(actor, org),
         {:ok, assignments} <- Catalog.performer_assignments(actor, org) do
      {:ok, Map.merge(team, %{performers: performers, assignments: assignments})}
    end
  end

  defp save_staff(actor, org, params, create?) do
    role = Enum.find([:owner, :admin, :performer], &(Atom.to_string(&1) == params["role"]))
    performer = id(params["performer_id"])
    branches = if role == :owner, do: [], else: branch_ids(params)
    opts = if role == :performer, do: [performer_id: performer], else: []

    cond do
      is_nil(role) ->
        {:error, :invalid_invitation}

      role == :performer and is_nil(performer) ->
        {:error, {:invalid_field, :performer_id}}

      create? ->
        Identity.create_staff(
          actor,
          org,
          params["email"],
          params["name"],
          role,
          branches,
          params["password"],
          opts
        )

      true ->
        Identity.invite_staff(actor, org, params["email"], params["name"], role, branches, opts)
    end
  end

  defp save_access(actor, organization, member, params, payments?) do
    fields = permission_fields(member, payments?)
    attrs = Map.new(fields, fn {key, _} -> {key, params[key] == "true"} end)

    Identity.update_member_access(
      actor,
      organization.id,
      member.id,
      branch_ids(params),
      attrs,
      params["revision"],
      payments? and member.role == :admin
    )
  end

  defp branch_ids(%{"branch_ids" => ids}) when is_list(ids),
    do: ids |> Enum.reject(&(&1 == "")) |> Enum.map(&id/1)

  defp branch_ids(_), do: []

  defp permission_fields(%{role: :admin}, payments?) do
    if payments?,
      do: localized_permissions(),
      else: Enum.reject(localized_permissions(), &(elem(&1, 0) == "refund_payments"))
  end

  defp permission_fields(_, _), do: Enum.take(localized_permissions(), 1)

  defp row_name(rows, id), do: Enum.find_value(rows, "—", &if(&1.id == id, do: &1.name))

  defp selected_branches(values, fallback),
    do: Enum.map(selected(values, "branch_ids", fallback), &to_string/1)

  defp selected(values, key, fallback), do: Map.get(values, key, fallback)

  defp save_performer(actor, org, params) do
    Catalog.create_performer(actor, org, Map.take(params, ["name"]))
  end
end

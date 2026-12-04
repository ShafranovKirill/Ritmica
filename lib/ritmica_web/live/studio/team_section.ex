defmodule RitmicaWeb.StudioLive.TeamSection do
  @moduledoc false
  use Phoenix.Component

  import RitmicaWeb.StudioLive.Editor, only: [editor: 1, value: 3]

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1, id: 1]
  import RitmicaWeb.WorkplaceLayout, only: [role_label: 1]

  alias Ritmica.{Catalog, Identity}
  alias Ritmica.Catalog.Performer
  alias RitmicaWeb.StudioLive

  embed_templates("team_section.html")

  attr(:data, :map, required: true)
  attr(:context, :map, required: true)
  def section(assigns), do: team_section(assigns)

  @permissions [
    {"view_contacts", "Просматривать контакты"},
    {"manage_notifications", "Настраивать служебные уведомления"},
    {"refund_payments", "Оформлять ручные возвраты"},
    {"cancel_in_bulk", "Снимать занятые смены и отменять занятия целиком"}
  ]

  def load(actor, org) do
    with {:ok, team} <- Identity.team(actor, org),
         {:ok, performers} <- Catalog.list_performers(actor, org),
         {:ok, assignments} <- Catalog.performer_assignments(actor, org) do
      {:ok, Map.merge(team, %{performers: performers, assignments: assignments})}
    end
  end

  defp invite(actor, org, params) do
    case params["role"] do
      "owner" ->
        Identity.invite_staff(actor, org, params["email"], params["name"], :owner, [])

      "admin" ->
        Identity.invite_staff(
          actor,
          org,
          params["email"],
          params["name"],
          :admin,
          branch_ids(params)
        )

      "performer" ->
        case id(params["performer_id"]) do
          nil ->
            {:error, {:invalid_field, :performer_id}}

          performer ->
            Identity.invite_staff(
              actor,
              org,
              params["email"],
              params["name"],
              :performer,
              branch_ids(params),
              performer_id: performer
            )
        end

      _ ->
        {:error, :invalid_invitation}
    end
  end

  defp save_access(actor, organization, member, params) do
    fields =
      if :payments in organization.enabled_blocks,
        do: @permissions,
        else: Enum.reject(@permissions, &(elem(&1, 0) == "refund_payments"))

    attrs = Map.new(fields, fn {key, _} -> {key, params[key] == "true"} end)

    Identity.update_member_access(actor, organization.id, member.id, branch_ids(params), attrs)
  end

  defp branch_ids(%{"branch_ids" => ids}) when is_list(ids),
    do: ids |> Enum.reject(&(&1 == "")) |> Enum.map(&id/1)

  defp branch_ids(_), do: []

  defp permission_fields(%{role: :admin}, org) do
    if :payments in org.enabled_blocks,
      do: @permissions,
      else: Enum.reject(@permissions, &(elem(&1, 0) == "refund_payments"))
  end

  defp permission_fields(_, _), do: Enum.take(@permissions, 1)

  defp row_name(rows, id), do: Enum.find_value(rows, "—", &if(&1.id == id, do: &1.name))

  defp selected_branches(values, fallback),
    do: Enum.map(selected(values, "branch_ids", fallback), &to_string/1)

  defp selected(values, key, fallback), do: Map.get(values, key, fallback)

  defp save_performer(actor, org, performer, params) do
    attrs = Map.take(params, ["name"])

    if performer,
      do: Catalog.update_performer(actor, org, performer.id, attrs),
      else: Catalog.create_performer(actor, org, attrs)
  end
end

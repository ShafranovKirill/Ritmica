defmodule Ritmica.Identity.PermissionReport do
  @moduledoc false
  alias Ritmica.Permissions

  def compare(members, policies) do
    members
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
  end
end

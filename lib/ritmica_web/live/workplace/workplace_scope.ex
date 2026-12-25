defmodule RitmicaWeb.WorkplaceScope do
  @moduledoc false
  alias Ritmica.{Organizations, Permissions}
  alias RitmicaWeb.{JournalPaths, OperationsNavigation, ReportNavigation}
  alias RitmicaWeb.WorkplaceSidebar.SidebarSections

  def entry_path(actor, organizations) do
    case Enum.find(organizations, &Map.get(&1, :setup_pending)) ||
           Enum.find(organizations, &(&1.role == :owner)) do
      %{id: id, setup_pending: true} ->
        "/panel/companies/#{id}"

      %{id: id, owner_setup: true} = org ->
        case Ritmica.Organizations.setup_progress(actor, id) do
          {:ok, %{next: action}}
          when action in [:create_branch, :create_staff, :create_category, :create_service] ->
            RitmicaWeb.SetupNavigation.path(id)

          _ ->
            owner_entry_path(actor, org)
        end

      %{id: _} = network ->
        owner_entry_path(actor, network)

      nil ->
        first_branch_path(actor, organizations)
    end
  end

  defp owner_entry_path(actor, %{id: id} = org) do
    case Organizations.list_branches(actor, id) do
      {:ok, [branch | _]} -> branch_entry_path(org, branch.id)
      _ -> RitmicaWeb.SetupNavigation.path(id)
    end
  end

  defp first_branch_path(actor, organizations) do
    branches = Organizations.workplace_branches(actor)
    orgs = Map.new(organizations, &{&1.id, &1})

    Enum.find_value(branches, fn branch ->
      if org = orgs[branch.organization_id], do: branch_entry_path(org, branch.id)
    end) ||
      case branches do
        [first | _] ->
          "/panel/companies/#{first.organization_id}"

        [] ->
          if org = List.first(organizations),
            do: "/panel/companies/#{org.id}"
      end
  end

  def organization_entry_path(actor, org_id) do
    with {:ok, [%{id: branch} | _]} <- Organizations.list_branches(actor, org_id),
         {:ok, organizations} <- Organizations.list_for_account(actor),
         org when not is_nil(org) <- Enum.find(organizations, &(&1.id == org_id)),
         path when is_binary(path) <- branch_entry_path(org, branch) do
      path
    else
      _ -> "/panel/companies/#{org_id}"
    end
  end

  def branch_entry_path(org, branch_id, context \\ %{}) do
    cond do
      Permissions.available?(org, :journal) ->
        JournalPaths.journal_path(
          org.id,
          branch_id,
          Map.take(context, ~w(day view mode return_view))
        )

      Permissions.available?(org, :schedule) ->
        "/panel/companies/#{org.id}/locations/#{branch_id}/work-schedule"

      Keyword.has_key?(ReportNavigation.sections(org), :personal_stats) ->
        ReportNavigation.path(org.id, :personal_stats, branch_id)

      Permissions.available?(org, :customers) ->
        OperationsNavigation.path(org.id, :clients, branch_id)

      true ->
        other_branch_entry_path(org, branch_id)
    end
  end

  defp other_branch_entry_path(org, branch_id) do
    SidebarSections.nav_groups(%{
      organization: org,
      branch: %{id: branch_id},
      section: nil,
      report_params: %{}
    })
    |> Enum.find_value(fn {_, _, links} ->
      Enum.find_value(links, fn
        # The overview's visit metrics require journal access.
        {:day_overview, _, _} -> nil
        {_, _, path} -> path
      end)
    end)
  end

  def context(socket, raw_org) do
    with {:ok, org} <- id_param(raw_org),
         %{} = organization <- Enum.find(socket.assigns.organizations, &(&1.id == org)) do
      with {:ok, branches} <- Organizations.list_branches(socket.assigns.actor, org) do
        {:ok, organization, branches}
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  defdelegate authenticated?(socket), to: RitmicaWeb.WorkplaceAuth

  defdelegate id_param(value), to: RitmicaWeb.PanelId
end

defmodule RitmicaWeb.WorkplaceScope do
  @moduledoc false
  alias Ritmica.{Organizations, Permissions, Workplace}
  alias RitmicaWeb.{JournalPaths, NetworkWorkspace, OperationsLive, ReportWorkspace}

  def entry_path(actor, organizations) do
    case Enum.find(organizations, &Map.get(&1, :setup_pending)) ||
           Enum.find(organizations, &(&1.role == :owner)) do
      %{id: id, setup_pending: true} ->
        "/admin/organizations/#{id}"

      %{mode: :master, owner_setup: true} = org ->
        owner_entry_path(actor, org)

      %{id: id, owner_setup: true} = org ->
        case Ritmica.Organizations.OwnerSetup.progress(actor, id) do
          {:ok, %{next: :create_branch}} ->
            RitmicaWeb.StudioLive.network_path(id, nil, %{"add_branch" => "1"})

          {:ok, %{next: action}}
          when action in [:create_staff, :create_category, :create_service] ->
            section =
              %{
                create_staff: :team,
                create_category: "services/categories",
                create_service: :services
              }[action]

            NetworkWorkspace.path(id, section, nil)

          {:ok, %{next: :preview_booking}} ->
            RitmicaWeb.PublicationLive.path(id)

          _ ->
            owner_entry_path(actor, org)
        end

      %{id: _} = network ->
        owner_entry_path(actor, network)

      nil ->
        first_branch_path(actor, organizations)
    end
  end

  defp owner_entry_path(actor, %{id: id} = network) do
    case Organizations.list_branches(actor, id) do
      {:ok, [branch]} -> JournalPaths.journal_path(id, branch.id, %{})
      {:ok, []} -> "/admin/organizations/#{id}"
      {:ok, [branch | _]} -> NetworkWorkspace.landing(network, branch.id)
      _ -> "/admin/organizations/#{id}"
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
          "/admin/organizations/#{first.organization_id}"

        [] ->
          if org = List.first(organizations),
            do: "/admin/organizations/#{org.id}"
      end
  end

  def organization_entry_path(actor, org_id) do
    with {:ok, [%{id: branch}]} <- Organizations.list_branches(actor, org_id),
         {:ok, organizations} <- Organizations.list_for_account(actor),
         org when not is_nil(org) <- Enum.find(organizations, &(&1.id == org_id)),
         path when is_binary(path) <- branch_entry_path(org, branch) do
      path
    else
      _ -> "/admin/organizations/#{org_id}"
    end
  end

  def branch_entry_path(org, branch_id, context \\ %{}) do
    cond do
      not Permissions.own_only?(org) or Permissions.available?(org, :journal) ->
        JournalPaths.journal_path(
          org.id,
          branch_id,
          Map.take(context, ~w(day view mode return_view))
        )

      Permissions.available?(org, :schedule) ->
        "/admin/organizations/#{org.id}/branches/#{branch_id}/work-schedule"

      Keyword.has_key?(ReportWorkspace.sections(org), :personal_stats) ->
        ReportWorkspace.path(org.id, :personal_stats, branch_id)

      Permissions.available?(org, :customers) ->
        OperationsLive.path(org.id, :clients, branch_id)

      true ->
        nil
    end
  end

  def context(socket, raw_org) do
    with {:ok, org} <- id_param(raw_org),
         %{} = organization <- Enum.find(socket.assigns.organizations, &(&1.id == org)),
         {:ok, branches} <- Organizations.list_branches(socket.assigns.actor, org) do
      {:ok, organization, branches}
    else
      _ -> {:error, :forbidden}
    end
  end

  def authenticated?(socket) do
    %{actor: actor, purpose: purpose, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, purpose))
  end

  def id_param(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_input}
    end
  end

  def id_param(_), do: {:error, :invalid_input}
end

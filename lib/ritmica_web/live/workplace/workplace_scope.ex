defmodule RitmicaWeb.WorkplaceScope do
  @moduledoc false
  alias Ritmica.{Organizations, Workplace}
  alias RitmicaWeb.{JournalPaths, NetworkWorkspace}

  def entry_path(actor, organizations) do
    case Enum.find(organizations, &(&1.role == :owner)) do
      %{id: id} = network ->
        case Organizations.list_branches(actor, id) do
          {:ok, [branch]} -> JournalPaths.journal_path(id, branch.id, %{})
          _ -> NetworkWorkspace.landing(network, nil)
        end

      nil ->
        first_branch_path(actor)
    end
  end

  defp first_branch_path(actor) do
    case Organizations.workplace_branches(actor) do
      [%{id: branch, organization_id: org} | _] -> JournalPaths.journal_path(org, branch, %{})
      [] -> nil
    end
  end

  def organization_entry_path(actor, org) do
    case Organizations.list_branches(actor, org) do
      {:ok, [%{id: branch}]} -> JournalPaths.journal_path(org, branch, %{})
      _ -> "/admin/organizations/#{org}"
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

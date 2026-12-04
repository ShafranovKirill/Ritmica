defmodule RitmicaWeb.WorkplaceScope do
  @moduledoc false
  alias Ritmica.{Organizations, Workplace}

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

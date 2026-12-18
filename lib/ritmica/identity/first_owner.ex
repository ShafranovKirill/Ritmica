defmodule Ritmica.Identity.FirstOwner do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Identity.{Membership, Team}

  def owner_invitation(actor, org) do
    Access.run_operator(actor, fn ->
      {:ok, Enum.find(Team.invitation_rows(org), &(&1.role == :owner))}
    end)
  end

  def setup(actor, org, setup) do
    Access.run_operator(actor, fn ->
      with {:ok, _} <- Access.lock_organization(org),
           false <-
             Repo.exists?(
               from(m in Membership,
                 where: m.organization_id == ^org and m.role == :owner and is_nil(m.revoked_at)
               )
             ),
           [] <- Enum.filter(Team.invitation_rows(org), &(&1.role == :owner)) do
        setup.()
      else
        {:error, _} = error -> error
        _ -> {:error, :already_invited}
      end
    end)
  end
end

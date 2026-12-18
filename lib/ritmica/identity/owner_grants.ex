defmodule Ritmica.Identity.OwnerGrants do
  @moduledoc "Apply an operator-authorized owner change under the caller's organization lock."
  import Ecto.Changeset
  alias Ritmica.{Access, Repo}
  alias Ritmica.Identity.{Account, Membership}

  def rename(id, attrs), do: Account.changeset(Repo.get!(Account, id), attrs) |> Repo.update()

  def grant(org, id) do
    case Repo.get_by(Membership, organization_id: org, account_id: id) do
      nil -> Repo.insert(%Membership{organization_id: org, account_id: id, role: :owner})
      %{role: :owner} = m -> m |> change(revoked_at: nil, dismissed_at: nil) |> Repo.update()
      _ -> {:error, :role_conflict}
    end
  end

  def revoke(org, id) do
    with {:ok, member} <-
           Access.found(
             Repo.get_by(Membership, organization_id: org, account_id: id, role: :owner)
           ) do
      member |> change(revoked_at: DateTime.utc_now()) |> Repo.update()
    end
  end
end

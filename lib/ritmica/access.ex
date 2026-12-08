defmodule Ritmica.Access do
  @moduledoc "Scope checks for trusted, authenticated account IDs supplied by entry points."
  import Ecto.Query

  alias Ritmica.Identity.{Account, Membership}
  alias Ritmica.Organizations.Branch
  alias Ritmica.Repo

  def run(account_id, organization_id, action, fun) do
    Repo.transact(fn ->
      with {:ok, membership} <- authorize(account_id, organization_id, action) do
        Ritmica.Audit.with_source(:staff, account_id, fn -> fun.(membership) end)
      end
    end)
  end

  def run_locked(account_id, organization_id, action, lock, fun) do
    with_organization(account_id, organization_id, action, lock, fn membership, _ ->
      fun.(membership)
    end)
  end

  def run_in_block(account_id, organization_id, action, block, fun, lock \\ "FOR SHARE") do
    with_organization(account_id, organization_id, action, lock, fn membership, organization ->
      if block in organization.enabled_blocks,
        do: fun.(membership),
        else: {:error, :block_disabled}
    end)
  end

  # Keep the same order as membership revocation for commands that lock the organization.
  defp with_organization(account_id, organization_id, action, lock, fun)
       when is_integer(organization_id) do
    Repo.transact(fn ->
      with {:ok, organization} <- found(Ritmica.Blocks.lock_organization(organization_id, lock)),
           {:ok, membership} <- authorize(account_id, organization_id, action) do
        Ritmica.Audit.with_source(:staff, account_id, fn -> fun.(membership, organization) end)
      end
    end)
  end

  defp with_organization(_, _, _, _, _), do: {:error, :forbidden}

  def run_operator(account_id, fun) do
    Repo.transact(fn ->
      with :ok <- operator(account_id), do: Ritmica.Audit.with_source(:operator, account_id, fun)
    end)
  end

  def operator(account_id) when is_integer(account_id) do
    if Repo.exists?(from(a in Account, where: a.id == ^account_id and a.operator)),
      do: :ok,
      else: {:error, :forbidden}
  end

  def operator(_), do: {:error, :forbidden}

  def authorize(account_id, organization_id, action)
      when is_integer(account_id) and is_integer(organization_id) do
    query =
      from(m in Membership,
        where:
          m.account_id == ^account_id and m.organization_id == ^organization_id and
            is_nil(m.revoked_at),
        join: org in Ritmica.Organizations.Organization,
        on: org.id == m.organization_id,
        select: {m, org.role_policies},
        lock: fragment("FOR SHARE OF ?", m)
      )

    with {member, policies} <- Repo.one(query) || visit_permissions(account_id, organization_id),
         true <- Ritmica.Permissions.allowed?(member, policies, action) do
      {:ok, Ritmica.Permissions.apply_flags(member, policies)}
    else
      _ -> {:error, :forbidden}
    end
  end

  def authorize(_, _, _), do: {:error, :forbidden}

  defp visit_permissions(actor, org) do
    case Ritmica.Workplace.operator_visit(actor) do
      %{organization_id: ^org} -> {visit_membership(actor, org), %{}}
      _ -> nil
    end
  end

  def visit_membership(actor, org) do
    %Membership{
      account_id: actor,
      organization_id: org,
      role: :owner,
      all_branches: true,
      view_contacts: true,
      refund_payments: true,
      cancel_in_bulk: true,
      manage_notifications: true
    }
  end

  def branches(%Membership{organization_id: organization_id, role: :owner}) do
    from(b in Branch, where: b.organization_id == ^organization_id)
  end

  def branches(%Membership{organization_id: organization_id, all_branches: true}) do
    from(b in Branch, where: b.organization_id == ^organization_id)
  end

  def branches(%Membership{organization_id: organization_id, id: membership_id}) do
    from(b in Branch,
      join: grant in "membership_branches",
      on: grant.branch_id == b.id and grant.organization_id == b.organization_id,
      where: b.organization_id == ^organization_id and grant.membership_id == ^membership_id
    )
  end

  def branch(membership, branch_id) when is_integer(branch_id) do
    membership
    |> branches()
    |> Repo.get(branch_id)
    |> found()
  end

  def branch(_, _), do: {:error, :not_found}

  def contacts?(membership), do: membership.role == :owner or membership.view_contacts

  def bulk_cancellation?(%Membership{role: :owner}), do: true
  def bulk_cancellation?(%Membership{role: :admin, cancel_in_bulk: granted}), do: granted
  def bulk_cancellation?(_), do: false

  def found(nil), do: {:error, :not_found}
  def found(result), do: {:ok, result}
end

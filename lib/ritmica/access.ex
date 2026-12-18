defmodule Ritmica.Access do
  @moduledoc "Scope checks for trusted, authenticated account IDs supplied by entry points."
  import Ecto.Query

  alias Ritmica.Identity.{Account, Membership}
  alias Ritmica.Organizations.Branch
  alias Ritmica.{OrganizationStorage, Repo}

  def run(account_id, organization_id, action, fun) do
    OrganizationStorage.for_account(account_id, organization_id, action, scoped(fun))
    |> access_result()
  end

  def run_locked(account_id, organization_id, action, lock, fun) do
    OrganizationStorage.for_account_locked(account_id, organization_id, action, lock, scoped(fun))
    |> access_result()
  end

  def run_in_block(account_id, organization_id, action, block, fun, lock \\ "FOR SHARE") do
    OrganizationStorage.for_account_in_block(
      account_id,
      organization_id,
      action,
      block,
      scoped(fun),
      lock
    )
    |> access_result()
  end

  defp scoped(fun),
    do: fn context, membership -> Repo.with_organization(context, fn -> fun.(membership) end) end

  defp access_result({:error, :organization_required}), do: {:error, :forbidden}
  defp access_result(result), do: result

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

  def authorize(
        account_id,
        organization_id,
        action,
        local_prefix \\ Repo.organization_prefix() || "public"
      )

  def authorize(account_id, organization_id, action, local_prefix)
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

    with {member, policies} <-
           Repo.one(query, prefix: "public") || visit_permissions(account_id, organization_id),
         true <- Ritmica.Permissions.allowed?(member, policies, action) do
      effective = Ritmica.Permissions.apply_flags(member, policies)
      # Only the membership passed to this operation receives the wider query scope.
      scoped =
        cond do
          action in [
            :network_reports,
            :network_customers,
            :network_records,
            :network_catalog,
            :shared_promotions,
            :shared_benefits,
            :manage_branches
          ] ->
            %{effective | organization_scope: true}

          action == :branch_settings and
              Ritmica.Permissions.available?(effective, :manage_branches) ->
            %{effective | organization_scope: true}

          true ->
            effective
        end

      authorize_profile(scoped, action, local_prefix)
    else
      _ -> {:error, :forbidden}
    end
  end

  def authorize(_, _, _, _), do: {:error, :forbidden}

  # Membership itself remains available so the workplace can explain a missing profile.
  defp authorize_profile(member, :member, _), do: {:ok, member}

  defp authorize_profile(%Membership{role: :performer} = member, _, prefix) do
    if Repo.exists?(branches(member), prefix: prefix),
      do: {:ok, member},
      else: {:error, :staff_profile_required}
  end

  defp authorize_profile(member, _, _), do: {:ok, member}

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

  def branches(%Membership{role: :performer} = member) do
    assigned =
      from(a in "performer_branches",
        join: p in Ritmica.Catalog.Performer,
        on: p.organization_id == a.organization_id and p.id == a.performer_id,
        where:
          a.organization_id == ^member.organization_id and a.active == true and
            p.account_id == ^member.account_id and not p.archived and is_nil(p.dismissed_at),
        select: a.branch_id
      )

    from(b in granted_branches(member), where: b.id in subquery(assigned))
  end

  def branches(member), do: granted_branches(member)

  defp granted_branches(%Membership{organization_id: organization_id, organization_scope: true}) do
    from(b in Branch, where: b.organization_id == ^organization_id)
  end

  defp granted_branches(%Membership{organization_id: organization_id, role: :owner}) do
    from(b in Branch, where: b.organization_id == ^organization_id)
  end

  defp granted_branches(%Membership{organization_id: organization_id, all_branches: true}) do
    from(b in Branch, where: b.organization_id == ^organization_id)
  end

  defp granted_branches(%Membership{organization_id: organization_id, id: membership_id}) do
    from(b in Branch,
      join: grant in "membership_branches",
      on: grant.branch_id == b.id and grant.organization_id == b.organization_id,
      where: b.organization_id == ^organization_id and grant.membership_id == ^membership_id
    )
  end

  def branch(membership, branch_id, opts \\ [])

  def branch(membership, branch_id, opts) when is_integer(branch_id) do
    membership
    |> branches()
    |> Repo.get(branch_id, opts)
    |> found()
  end

  def branch(_, _, _), do: {:error, :not_found}

  def contacts?(membership), do: membership.role == :owner or membership.view_contacts

  def bulk_cancellation?(%Membership{role: :owner}), do: true
  def bulk_cancellation?(%Membership{role: :admin, cancel_in_bulk: granted}), do: granted
  def bulk_cancellation?(_), do: false

  def found(nil), do: {:error, :not_found}
  def found(result), do: {:ok, result}

  def bulk_cancellation?(actor, org), do: run(actor, org, :member, &{:ok, bulk_cancellation?(&1)})
end

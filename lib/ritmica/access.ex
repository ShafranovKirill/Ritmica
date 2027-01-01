defmodule Ritmica.Access do
  @moduledoc "Scope checks for trusted, authenticated account IDs supplied by entry points."
  import Ecto.Query

  # This is the effective scope for a single authorized operation, never a writable membership.
  @enforce_keys [:organization_id, :account_id, :role]
  defstruct [
    :id,
    :organization_id,
    :account_id,
    :role,
    :custom_role,
    :role_profile,
    :assigned_role,
    role_policies: %{},
    organization_scope: false,
    all_branches: false,
    view_contacts: false,
    refund_payments: false,
    cancel_in_bulk: false,
    manage_notifications: false
  ]

  alias Ritmica.Access.Grant
  alias Ritmica.Access.{Account, OperatorVisit, Policy, Staff}
  alias Ritmica.Access.Branch
  alias Ritmica.{OrganizationStorage, Repo}

  @doc "Locks the route before membership and business rows, then checks the account's rights."
  def for_account(account_id, organization_id, action, callback)
      when is_integer(organization_id) and organization_id > 0 do
    with_account(account_id, organization_id, action, nil, callback)
  end

  def for_account(_, _, _, _), do: {:error, :organization_required}

  @doc "Checks a block under the organization lock before taking the membership lock."
  def for_account_in_block(
        account_id,
        organization_id,
        action,
        block,
        callback,
        lock \\ "FOR SHARE"
      )

  def for_account_in_block(account_id, organization_id, action, block, callback, lock)
      when is_integer(organization_id) and organization_id > 0 do
    with_account(account_id, organization_id, action, {:block, block, lock}, callback)
  end

  def for_account_in_block(_, _, _, _, _, _), do: {:error, :organization_required}

  def for_account_locked(account_id, organization_id, action, lock, callback)
      when is_integer(organization_id) and organization_id > 0 do
    with_account(account_id, organization_id, action, {:lock, lock}, callback)
  end

  def for_account_locked(_, _, _, _, _), do: {:error, :organization_required}

  defp with_account(account_id, organization_id, action, requirement, callback) do
    Repo.transact(fn ->
      with {:ok, context} <- OrganizationStorage.lock_context(organization_id),
           :ok <- check_organization(organization_id, requirement),
           {:ok, member} <-
             authorize(account_id, organization_id, action, OrganizationStorage.prefix(context)) do
        if requirement == :team_read do
          Repo.journal_read(fn -> callback.(context, member) end)
        else
          Ritmica.Audit.Source.with_source(:staff, account_id, fn ->
            callback.(context, member)
          end)
        end
      else
        {:error, :not_found} -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  @doc "Team directory only. Keep the route and membership locks without installing write triggers' actor."
  def read_team(actor, org, fun) when is_integer(org) and org > 0 do
    with_account(actor, org, :manage, :team_read, scoped(fun))
    |> access_result()
  end

  def read_team(_, _, _), do: {:error, :forbidden}

  @doc "One journal operation. No audit source is installed for this read."
  def read_journal(actor, org, fun) when is_integer(org) and org > 0 do
    Repo.transact(fn ->
      Repo.journal_read(fn ->
        with {:ok, context} <- OrganizationStorage.lock_context(org),
             %{} = company <- Ritmica.Blocks.lock_organization(org, "FOR SHARE"),
             {:ok, member} <- authorize(actor, org, :journal, OrganizationStorage.prefix(context)) do
          Repo.with_organization(context, fn ->
            primary =
              if context.source == :studio,
                do: context.primary_form_id,
                else: company.primary_form_id

            facts = Map.take(company, [:id, :enabled_blocks, :catalog_public, :mode])
            fun.(member, Map.put(facts, :primary_form_id, primary))
          end)
        else
          {:error, :staff_profile_required} = error -> error
          _ -> {:error, :forbidden}
        end
      end)
    end)
  end

  def read_journal(_, _, _), do: {:error, :forbidden}

  def lock_organization(organization_id) when is_integer(organization_id),
    do: found(Ritmica.Blocks.lock_organization(organization_id, "FOR NO KEY UPDATE"))

  def lock_organization(_), do: {:error, :not_found}

  defp check_organization(_, nil), do: :ok
  defp check_organization(_, :team_read), do: :ok

  defp check_organization(organization_id, {:lock, lock}) do
    case Ritmica.Blocks.lock_organization(organization_id, lock) do
      nil -> {:error, :not_found}
      _organization -> :ok
    end
  end

  defp check_organization(organization_id, {:block, block, lock}) do
    Ritmica.Blocks.check_enabled(organization_id, block, lock)
  end

  def run(account_id, organization_id, action, fun) do
    for_account(account_id, organization_id, action, scoped(fun))
    |> access_result()
  end

  def run_locked(account_id, organization_id, action, lock, fun) do
    for_account_locked(account_id, organization_id, action, lock, scoped(fun))
    |> access_result()
  end

  def run_in_block(account_id, organization_id, action, block, fun, lock \\ "FOR SHARE") do
    for_account_in_block(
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
      with :ok <- operator(account_id),
           do: Ritmica.Audit.Source.with_source(:operator, account_id, fun)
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
      from(m in Grant,
        where:
          m.account_id == ^account_id and m.organization_id == ^organization_id and
            is_nil(m.revoked_at),
        join: org in Policy,
        on: org.id == m.organization_id,
        select:
          {%__MODULE__{
             id: m.id,
             organization_id: m.organization_id,
             account_id: m.account_id,
             role: m.role,
             custom_role: m.custom_role,
             role_profile: m.role_profile,
             all_branches: m.all_branches,
             view_contacts: m.view_contacts,
             refund_payments: m.refund_payments,
             cancel_in_bulk: m.cancel_in_bulk,
             manage_notifications: m.manage_notifications
           }, org.role_policies},
        lock: fragment("FOR SHARE OF ?", m)
      )

    with {member, policies} <-
           Repo.one(query, prefix: "public") || visit_permissions(account_id, organization_id),
         true <- Ritmica.Permissions.allowed?(member, policies, action) do
      scoped = Ritmica.Permissions.for_action(member, policies, action)

      with {:ok, _} = result <- authorize_profile(scoped, action, local_prefix),
           :ok <- verify_access(scoped, :account_company, {:company, organization_id}) do
        result
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  def authorize(_, _, _, _), do: {:error, :forbidden}

  # Membership itself remains available so the workplace can explain a missing profile.
  defp authorize_profile(member, :member, _), do: {:ok, member}

  defp authorize_profile(%__MODULE__{role: :performer} = member, _, prefix) do
    if Repo.exists?(branches(member), prefix: prefix),
      do: {:ok, member},
      else: {:error, :staff_profile_required}
  end

  defp authorize_profile(member, _, _), do: {:ok, member}

  defp visit_permissions(actor, org) do
    case OperatorVisit.operator_visit(actor) do
      %{organization_id: ^org} -> {visit_membership(actor, org), %{}}
      _ -> nil
    end
  end

  def visit_membership(actor, org) do
    %__MODULE__{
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

  def branches(member), do: restrict_branches(Branch, member)

  def restrict_branches(query, %__MODULE__{role: :performer} = member) do
    assigned =
      from(a in "performer_branches",
        join: p in Staff,
        on: p.organization_id == a.organization_id and p.id == a.performer_id,
        where:
          a.organization_id == ^member.organization_id and a.active == true and
            p.account_id == ^member.account_id and not p.archived and is_nil(p.dismissed_at),
        select: a.branch_id
      )

    from(b in granted_branches(query, member), where: b.id in subquery(assigned))
  end

  def restrict_branches(query, member), do: granted_branches(query, member)

  defp granted_branches(query, %__MODULE__{
         organization_id: organization_id,
         organization_scope: true
       }) do
    from(b in query, where: b.organization_id == ^organization_id)
  end

  defp granted_branches(query, %__MODULE__{organization_id: organization_id, role: :owner}) do
    from(b in query, where: b.organization_id == ^organization_id)
  end

  defp granted_branches(query, %__MODULE__{organization_id: organization_id, all_branches: true}) do
    from(b in query, where: b.organization_id == ^organization_id)
  end

  defp granted_branches(query, %__MODULE__{organization_id: organization_id, id: membership_id}) do
    from(b in query,
      join: grant in "membership_branches",
      on: grant.branch_id == b.id and grant.organization_id == b.organization_id,
      where: b.organization_id == ^organization_id and grant.membership_id == ^membership_id
    )
  end

  def branch(membership, branch_id, opts \\ [])

  def branch(membership, branch_id, opts) when is_integer(branch_id) do
    with {:ok, branch} <- found(Repo.get(branches(membership), branch_id, opts)),
         :ok <- verify_access(membership, :account_location, {:location, branch.id}) do
      {:ok, branch}
    end
  end

  def branch(_, _, _), do: {:error, :not_found}

  # Same membership and performer restrictions as branch/3. Only IDs
  # are needed for reservations spanning several locations.
  def branches_allowed?(%__MODULE__{}, []), do: true

  def branches_allowed?(%__MODULE__{} = member, [id]),
    do: match?({:ok, _}, branch(member, id))

  def branches_allowed?(%__MODULE__{} = member, ids) do
    requested = MapSet.new(ids)

    Enum.all?(requested, &is_integer/1) and
      from(b in branches(member), where: b.id in ^ids, select: b.id)
      |> Repo.all()
      |> MapSet.new() == requested and
      Enum.all?(requested, &(verify_access(member, :account_location, {:location, &1}) == :ok))
  end

  defp verify_access(member, key, target) do
    q = %{key: {:access, key}, scope: :company}

    Ritmica.RelationRead.exists(
      Ritmica.Access.RelationDirectory,
      q,
      {:account, member.account_id},
      target,
      true
    )
  end

  def contacts?(membership), do: membership.role == :owner or membership.view_contacts

  def bulk_cancellation?(%__MODULE__{role: :owner}), do: true
  def bulk_cancellation?(%__MODULE__{role: :admin, cancel_in_bulk: granted}), do: granted
  def bulk_cancellation?(_), do: false

  def found(nil), do: {:error, :not_found}
  def found(result), do: {:ok, result}

  def bulk_cancellation?(actor, org), do: run(actor, org, :member, &{:ok, bulk_cancellation?(&1)})
end

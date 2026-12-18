defmodule Ritmica.Payments.Transaction do
  @moduledoc "Organization lock and cash journal writes shared by payment commands."

  alias Ritmica.{Access, Blocks, OrganizationStorage, Repo}
  alias Ritmica.Payments.CashEntry

  @write "FOR NO KEY UPDATE"

  def enabled(org) do
    case Blocks.lock_organization(org, "FOR SHARE") do
      %{enabled_blocks: blocks} ->
        if :payments in blocks, do: :ok, else: {:error, :block_disabled}

      nil ->
        {:error, :not_found}
    end
  end

  def managed(actor, org, action \\ :finance, fun) do
    Access.run_locked(actor, org, action, @write, manager(fun))
  end

  @doc "Read enabled finance screens under a shared module and membership check."
  def read(actor, org, block, fun) when block in [:payments, :passes_and_gift_cards] do
    Access.run_in_block(actor, org, :finance, block, manager(fun))
  end

  @doc "Existing ledger entries remain auditable after sales are disabled."
  def read_history(actor, org, fun) do
    Access.run_locked(actor, org, :finance, "FOR SHARE", manager(fun))
  end

  defp manager(fun) do
    fn member ->
      if member.role in [:owner, :admin], do: fun.(member), else: {:error, :forbidden}
    end
  end

  def transact(org, fun) do
    OrganizationStorage.for_organization(org, fn context ->
      Repo.with_organization(context, fn ->
        with {:ok, _} <- Access.found(Blocks.lock_organization(org, @write)), do: fun.()
      end)
    end)
  end

  @doc "Record a charge or refund inside the caller’s payment transaction."
  def cash_entry(attempt, refund) do
    amount = if refund, do: refund.amount_minor, else: attempt.amount_minor

    Repo.insert(%CashEntry{
      organization_id: attempt.organization_id,
      attempt_id: attempt.id,
      refund_id: refund && refund.id,
      actor_id: (refund && refund.actor_id) || attempt.actor_id,
      kind: if(refund, do: :refund, else: :charge),
      amount_minor: amount,
      currency: attempt.currency,
      reference: if(refund, do: refund.reference, else: attempt.reference)
    })
  end
end

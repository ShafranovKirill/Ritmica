defmodule Ritmica.Access.OperatorVisit do
  @moduledoc "Resolve the original operator for history, and validate both sessions for access."
  import Ecto.Query
  alias Ritmica.Access.{Account, Session}
  alias Ritmica.Repo

  def audit_actor(nil), do: nil

  def audit_actor(actor) do
    Repo.one(
      from(s in Session,
        join: parent in Session,
        on: parent.digest == s.operator_digest,
        where: s.account_id == ^actor and not is_nil(s.operator_digest),
        select: parent.account_id
      )
    ) || actor
  end

  def operator_visit(actor) do
    now = DateTime.utc_now()

    Repo.one(
      from(s in Session,
        join: parent in Session,
        on: parent.digest == s.operator_digest,
        join: op in Account,
        on: op.id == parent.account_id,
        where:
          s.account_id == ^actor and not is_nil(s.operator_digest) and op.operator and
            is_nil(parent.revoked_at) and is_nil(s.revoked_at) and parent.expires_at > ^now and
            s.expires_at > ^now,
        select: %{
          organization_id: s.organization_id,
          operator_id: op.id,
          parent_digest: parent.digest
        }
      )
    )
  end
end

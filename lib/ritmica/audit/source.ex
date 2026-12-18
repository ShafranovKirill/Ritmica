defmodule Ritmica.Audit.Source do
  @moduledoc false
  alias Ritmica.Repo

  # Scope PostgreSQL triggers to the authenticated command, including bulk writes.
  # Restore an outer scope when commands nest inside the same transaction.
  def with_source(kind, actor, fun)
      when kind in [:staff, :operator, :guest, :customer, :account, :system] do
    actual_actor =
      if kind in [:staff, :account],
        do: Ritmica.Access.OperatorVisit.audit_actor(actor),
        else: actor

    kind = if actual_actor != actor, do: :operator, else: kind

    %{rows: [[previous_actor, previous_kind]]} =
      Repo.query!(
        """
        WITH previous AS MATERIALIZED (
          SELECT current_setting('ritmica.actor', true) AS actor,
                 current_setting('ritmica.initiator', true) AS kind
        )
        SELECT actor, kind FROM previous
        WHERE set_config('ritmica.actor',$1,true) IS NOT NULL
          AND set_config('ritmica.initiator',$2,true) IS NOT NULL
        """,
        [to_string(actual_actor), to_string(kind)]
      )

    case fun.() do
      {:error, _} = error ->
        # A failed nested Ecto transaction can already be rollback-only.
        # PostgreSQL restores the previous settings on rollback.
        error

      result ->
        Repo.query!(
          "SELECT set_config('ritmica.actor',$1,true), set_config('ritmica.initiator',$2,true)",
          [previous_actor || "", previous_kind || ""]
        )

        result
    end
  end
end

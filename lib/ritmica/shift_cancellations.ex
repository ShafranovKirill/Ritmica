defmodule Ritmica.ShiftCancellations do
  @moduledoc "Versioned cancellation of a performer's branch workday."
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Ritmica.{Access, Payments, Repo, Workplace}
  alias Ritmica.Payments.{ShiftCancellation, ShiftItem}
  alias Ritmica.ShiftCancellations.{Execution, Preview}

  import Ritmica.ShiftCancellations.Preview,
    only: [
      allowed: 2,
      bulk_permission: 1,
      digest: 1,
      obligations: 2,
      plan: 4,
      projected: 2,
      visible_obligations: 2
    ]

  defdelegate preview(actor, org, branch, performer, day), to: Preview
  defdelegate preview_session(actor, org, id, reason), to: Preview
  defdelegate process(id), to: Execution

  def request_code(actor, org, id, version, browser, ip) do
    with {:ok, row} <- authorized_preview(actor, org, id, version) do
      Workplace.issue_confirmation(actor, confirmation_scope(row), browser, ip)
    end
  end

  def confirm_code(actor, org, id, version, browser, challenge, code) do
    with {:ok, row} <- authorized_preview(actor, org, id, version) do
      Workplace.confirm_code(actor, confirmation_scope(row), browser, challenge, code)
    end
  end

  defp authorized_preview(actor, org, id, version) do
    Payments.managed(actor, org, :bulk, fn member ->
      with :ok <- bulk_permission(member),
           {:ok, row} <-
             Access.found(Repo.get_by(ShiftCancellation, organization_id: org, id: id)),
           true <- row.actor_id == actor and row.digest == version and row.status == :preview,
           :gt <- DateTime.compare(row.expires_at, DateTime.utc_now()),
           {:ok, branch} <- Access.branch(member, row.branch_id),
           :ok <- current_session_preview(row, branch) do
        {:ok, row}
      else
        false -> {:error, :invalid_confirmation}
        order when order in [:lt, :eq] -> {:error, :stale_preview}
        error -> error
      end
    end)
  end

  defp current_session_preview(%{session_id: nil}, _branch), do: :ok

  defp current_session_preview(row, branch) do
    fresh(row, digest(plan(branch, row.performer_id, row.day, row.session_id)))
  end

  defp confirmation_scope(row), do: {:bulk_cancel, row.organization_id, row.id, row.digest}

  def confirm(actor, org, id, version, proof) when is_integer(id) and is_binary(version) do
    Payments.managed(actor, org, :bulk, fn member ->
      with :ok <- bulk_permission(member),
           {:ok, row} <-
             Access.found(Repo.get_by(ShiftCancellation, organization_id: org, id: id)),
           true <- actor == row.actor_id and version == row.digest,
           {:ok, branch} <- Access.branch(member, row.branch_id) do
        case if(row.status == :preview, do: start(member, row, branch, proof), else: {:ok, row}) do
          {:ok, row} -> {:ok, projected(row, member)}
          error -> error
        end
      else
        false -> {:error, :invalid_confirmation}
        error -> error
      end
    end)
  end

  defp start(member, row, branch, proof) do
    org = row.organization_id
    actor = member.account_id
    plan = plan(branch, row.performer_id, row.day, row.session_id)
    current = digest(plan)

    with :ok <- bulk_permission(member),
         :ok <- allowed(member, plan),
         :ok <- fresh(row, current),
         :ok <- verify_proof(actor, org, row, proof),
         :ok <- close_scope(row, branch, plan),
         {:ok, row} <- Repo.update(change(row, status: :running)),
         :ok <- create_items(row, plan),
         {:ok, _} <- Payments.enqueue(:shift, row.id, row.organization_id, []) do
      {:ok, row}
    end
  end

  defp close_scope(%{session_id: nil} = row, branch, _) do
    with {:ok, _} <-
           Ritmica.Scheduling.Workdays.save_rule(
             row.actor_id,
             row.organization_id,
             branch.id,
             row.performer_id,
             %{
               kind: :closed,
               day: row.day
             }
           ),
         do: :ok
  end

  defp close_scope(%{session_id: id}, _, %{sessions: [id]}) do
    if session_closing?(id), do: {:error, :stale_preview}, else: :ok
  end

  defp close_scope(_, _, _), do: {:error, :stale_preview}

  defp fresh(row, digest) do
    if row.digest == digest and DateTime.compare(DateTime.utc_now(), row.expires_at) == :lt,
      do: :ok,
      else: {:error, :stale_preview}
  end

  # The staff identity layer supplies the separately approved proof mechanism.
  defp verify_proof(actor, org, row, proof) do
    case Application.get_env(:ritmica, :shift_confirmation_verifier) do
      verifier when is_function(verifier, 4) ->
        if verifier.(actor, org, {row.id, row.digest}, proof) == :ok,
          do: :ok,
          else: {:error, :invalid_confirmation}

      _ ->
        if Workplace.confirmed?(actor, confirmation_scope(row), proof),
          do: :ok,
          else: {:error, :strong_confirmation_required}
    end
  end

  def progress(actor, org, id) do
    Payments.managed(actor, org, :bulk, fn member ->
      with :ok <- bulk_permission(member),
           {:ok, row} <-
             Access.found(Repo.get_by(ShiftCancellation, organization_id: org, id: id)),
           true <- member.role == :owner or member.account_id == row.actor_id,
           {:ok, _} <- Access.branch(member, row.branch_id) do
        {:ok,
         %{
           cancellation: projected(row, member),
           obligations:
             visible_obligations(
               member,
               obligations(row.organization_id, row.summary["bookings"])
             ),
           items:
             Repo.all(from(i in ShiftItem, where: i.cancellation_id == ^row.id, order_by: i.id))
         }}
      else
        false -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def session_operation(actor, org, session) do
    Access.run(actor, org, :bulk, fn member ->
      with :ok <- bulk_permission(member),
           {:ok, _} <- Ritmica.Scheduling.SeriesCommands.note_target(member, :session, session) do
        query =
          from(row in ShiftCancellation,
            where:
              row.organization_id == ^org and row.session_id == ^session and
                row.status in [:running, :done],
            order_by: [desc: row.id],
            limit: 1,
            select: row.id
          )

        query =
          if member.role == :owner,
            do: query,
            else: from(row in query, where: row.actor_id == ^actor)

        {:ok, Repo.one(query)}
      end
    end)
  end

  defdelegate session_closing?(id), to: Preview

  defp create_items(row, plan) do
    now = DateTime.utc_now()

    attrs = %{
      organization_id: row.organization_id,
      cancellation_id: row.id,
      status: :pending,
      inserted_at: now,
      updated_at: now
    }

    sessions = Enum.map(plan.sessions, &Map.put(attrs, :session_id, &1))
    bookings = for b <- plan.bookings, is_nil(b.session_id), do: Map.put(attrs, :booking_id, b.id)
    Repo.insert_all(ShiftItem, sessions)
    Repo.insert_all(ShiftItem, bookings)
    :ok
  end
end

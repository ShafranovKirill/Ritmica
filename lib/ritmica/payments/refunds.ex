defmodule Ritmica.Payments.Refunds do
  @moduledoc "Cancellation decisions, payment transfers and refunds to the original seller."
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Ritmica.{Payments, Repo}

  alias Ritmica.Payments.{
    Attempt,
    Decision,
    Fiscal,
    Policy,
    Queries,
    Refund,
    Share,
    Transaction,
    Worker,
    YooKassa
  }

  alias Ritmica.Command
  alias Ritmica.Scheduling.{Booking, Event, Journal}

  def decide(actor, org, key, booking_id, amount, reason)
      when is_integer(amount) and amount >= 0 and is_binary(reason) do
    Transaction.managed(actor, org, fn member ->
      with true <- member.role == :owner or member.refund_payments,
           true <- valid_reason?(reason),
           {:ok, booking} <- Journal.note_target(member, booking_id),
           {%Share{} = share, %Attempt{status: :succeeded} = attempt} <- allocation(booking.id) do
        Command.run(
          org,
          "payment.refund",
          key,
          {actor, booking_id, amount, reason},
          fn ->
            with false <- booking.payment_hold,
                 {:ok, item} <- approve(booking, share, attempt, actor, key, amount, reason) do
              {:ok, [item.id]}
            else
              true -> {:error, :invalid_booking_state}
              error -> error
            end
          end,
          &{:ok, &1}
        )
        |> case do
          {:ok, [id]} -> {:ok, Repo.get!(Decision, id)}
          error -> error
        end
      else
        false -> {:error, :forbidden_or_invalid_reason}
        nil -> {:error, :not_paid}
        {_, _} -> {:error, :payment_pending}
        error -> error
      end
    end)
  end

  defp approve(booking, share, attempt, actor, key, amount, reason) do
    decision = Repo.get_by(Decision, share_id: share.id)
    operation = "manual:" <> Base.url_encode64(:crypto.hash(:sha256, key), padding: false)

    with true <- amount <= remaining(attempt, share),
         {:ok, decision} <- put_decision(decision, booking, share, actor, amount, reason),
         {:ok, _} <-
           if(amount == 0,
             do: {:ok, nil},
             else: request(attempt, share, operation, actor, amount, reason)
           ) do
      {:ok, decision}
    else
      false -> {:error, :amount_exceeds_balance}
      error -> error
    end
  end

  defp put_decision(nil, booking, share, actor, amount, reason) do
    Repo.insert(%Decision{
      organization_id: booking.organization_id,
      booking_id: booking.id,
      share_id: share.id,
      actor_id: actor,
      status: :approved,
      initiative: :studio,
      suggested_minor: amount,
      approved_minor: amount,
      reason: reason
    })
  end

  defp put_decision(decision, _, _, actor, amount, reason) do
    Repo.update(
      change(decision, actor_id: actor, status: :approved, approved_minor: amount, reason: reason)
    )
  end

  def funded?(booking_id), do: match?({_, %Attempt{status: :succeeded}}, allocation(booking_id))

  def transition(booking, :completed, _, _, _) do
    case allocation(booking.id) do
      {share, %Attempt{status: :succeeded} = attempt} ->
        with {:ok, _} <- Fiscal.settlement(attempt, share, booking), do: :ok

      _ ->
        :ok
    end
  end

  def transition(booking, status, initiative, actor, reason)
      when status in [:cancelled, :no_show] do
    case allocation(booking.id) do
      {%Share{amount_minor: amount} = share, attempt} when amount > 0 ->
        initiative = if status == :no_show, do: :no_show, else: initiative
        available = remaining(attempt, share)
        {automatic, suggested} = decision_amount(booking, share, initiative, available)
        outcome = if automatic, do: :automatic, else: :review

        existing = Repo.get_by(Decision, share_id: share.id)

        fields = [
          actor_id: actor,
          initiative: initiative,
          status: outcome,
          reason: reason,
          suggested_minor: suggested,
          approved_minor: if(automatic, do: suggested)
        ]

        with {:ok, decision} <-
               (existing ||
                  %Decision{
                    organization_id: booking.organization_id,
                    booking_id: booking.id,
                    share_id: share.id
                  })
               |> change(fields)
               |> Repo.insert_or_update(),
             :ok <- automatic_refund(attempt, share, decision) do
          :ok
        end

      _ ->
        :ok
    end
  end

  defp decision_amount(_booking, _share, :studio, available), do: {true, available}

  defp decision_amount(booking, share, :customer, available) do
    if timely?(booking),
      do: {true, available},
      else: {false, min(available, percentage(share, "late_refund_percent"))}
  end

  defp decision_amount(_booking, share, :no_show, available),
    do: {false, min(available, percentage(share, "no_show_refund_percent"))}

  defp percentage(share, key), do: div(share.amount_minor * Map.get(share.policy, key, 0), 100)

  def timely?(booking) do
    minutes = get_in(booking.terms, ["policy", "cancellation_notice_minutes"]) || 0

    DateTime.compare(DateTime.utc_now(), DateTime.add(booking.starts_at, -minutes, :minute)) ==
      :lt
  end

  def settle_cancelled_link(%Attempt{kind: :link} = attempt) do
    Enum.reduce_while(Queries.shares(attempt), :ok, fn share, :ok ->
      case Repo.get_by(Decision, share_id: share.id) do
        nil ->
          booking = Repo.get!(Booking, share.booking_id)

          result =
            if booking.status == :completed,
              do: Fiscal.settlement(attempt, share, booking),
              else: {:ok, nil}

          case result do
            {:ok, _} -> {:cont, :ok}
            error -> {:halt, error}
          end

        %Decision{status: :superseded} ->
          {:cont, :ok}

        decision ->
          case automatic_refund(attempt, share, decision) do
            :ok -> {:cont, :ok}
            error -> {:halt, error}
          end
      end
    end)
  end

  def settle_cancelled_link(_), do: :ok

  defp automatic_refund(
         %Attempt{status: :succeeded} = attempt,
         share,
         %{status: :automatic, approved_minor: amount} = decision
       )
       when amount > 0 do
    with {:ok, _} <-
           request(
             attempt,
             share,
             "decision:#{decision.id}",
             decision.actor_id,
             amount,
             decision.reason
           ),
         do: :ok
  end

  defp automatic_refund(_, _, _), do: :ok

  def late(attempt),
    do: request(attempt, nil, "late", nil, attempt.amount_minor, "reservation_released")

  defp request(attempt, share, operation, actor, amount, reason) do
    case Repo.get_by(Refund, attempt_id: attempt.id, operation: operation) do
      nil ->
        attrs = %Refund{
          organization_id: attempt.organization_id,
          attempt_id: attempt.id,
          share_id: share && share.id,
          actor_id: actor,
          reference: Ecto.UUID.generate(),
          status: :pending,
          amount_minor: amount,
          operation: operation,
          reason: reason
        }

        with {:ok, refund} <- Repo.insert(attrs),
             :ok <- refund_event(refund, :refund_started) do
          if attempt.kind == :cash do
            succeed(refund, attempt)
          else
            with {:ok, _} <- Worker.enqueue(:refund, refund.id, attempt.organization_id, []),
                 do: {:ok, refund}
          end
        end

      refund ->
        {:ok, refund}
    end
  end

  def settle(refund, attempt, payload) do
    Transaction.transact(attempt.organization_id, fn ->
      current = Repo.get!(Refund, refund.id)
      external = payload["id"]

      cond do
        not YooKassa.valid_id?(external) or current.external_id not in [nil, external] or
          payload["payment_id"] != attempt.external_id or
          get_in(payload, ["metadata", "ritmica_refund"]) != current.reference or
          (Map.has_key?(payload, "test") and
             payload["test"] !=
               (Repo.get!(Ritmica.Payments.Store, attempt.store_id).mode == :test)) or
            not YooKassa.matches_amount?(
              payload["amount"],
              current.amount_minor,
              attempt.currency
            ) ->
          {:error, :provider_mismatch}

        current.status in [:succeeded, :canceled] ->
          {:ok, current}

        payload["status"] in ["pending", "succeeded", "canceled"] ->
          with {:ok, current} <- Repo.update(change(current, external_id: external)) do
            case payload["status"] do
              "succeeded" -> succeed(current, attempt)
              "canceled" -> Repo.update(change(current, status: :canceled))
              "pending" -> {:ok, current}
            end
          end

        true ->
          {:error, :provider_mismatch}
      end
    end)
  end

  defp succeed(refund, attempt) do
    with {:ok, refund} <- Repo.update(change(refund, status: :succeeded)),
         {:ok, _} <- Transaction.cash_entry(attempt, refund),
         {:ok, _} <- Fiscal.refund(attempt, refund),
         :ok <- refund_event(refund, :refund_completed),
         do: {:ok, refund}
  end

  defp refund_event(refund, kind) do
    shares =
      if refund.share_id do
        [Repo.get!(Share, refund.share_id)]
      else
        Repo.all(from(s in Share, where: s.attempt_id == ^refund.attempt_id, order_by: s.id))
      end

    allocations = refund_allocations(refund, shares)

    Enum.reduce_while(shares, :ok, fn share, :ok ->
      booking = Repo.get!(Booking, share.booking_id)

      case Event.record(
             booking,
             {:staff, refund.actor_id},
             kind,
             nil,
             nil,
             refund.id,
             Map.fetch!(allocations, share.id)
           ) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp refund_allocations(%Refund{share_id: share_id, amount_minor: amount}, [share])
       when not is_nil(share_id),
       do: %{share.id => amount}

  defp refund_allocations(refund, shares) do
    total = Enum.sum(Enum.map(shares, & &1.amount_minor))
    attempt = Repo.get!(Attempt, refund.attempt_id)

    if total > 0 and total == attempt.amount_minor and total == refund.amount_minor,
      do: Map.new(shares, &{&1.id, &1.amount_minor}),
      else: Map.new(shares, &{&1.id, nil})
  end

  def move(original, replacement) do
    case allocation(original.id) do
      nil ->
        :ok

      {share, %Attempt{status: :succeeded} = attempt} ->
        policy =
          Repo.get_by(Policy,
            organization_id: original.organization_id,
            service_id: replacement.service_id
          )

        equivalent =
          original.service_id == replacement.service_id and
            original.price_minor == replacement.price_minor and
            original.currency == replacement.currency and
            (is_nil(attempt.store_id) or is_nil(policy) or policy.store_id == attempt.store_id) and
            DateTime.compare(DateTime.utc_now(), original.starts_at) == :lt and
            remaining(attempt, share) == share.amount_minor and
            is_nil(Repo.get_by(Decision, share_id: share.id))

        if equivalent do
          with {:ok, _} <- Repo.update(change(share, active: false)),
               {:ok, _} <-
                 Repo.insert(%Share{
                   organization_id: share.organization_id,
                   attempt_id: share.attempt_id,
                   booking_id: replacement.id,
                   amount_minor: share.amount_minor,
                   policy: share.policy,
                   active: true
                 }),
               do: :ok
        else
          {:error, :payment_adjustment_required}
        end

      {_, _} ->
        {:error, :payment_pending}
    end
  end

  def release_session_holds(org, session_id) do
    attempts =
      Repo.all(
        from(b in Booking,
          join: s in Share,
          on: s.booking_id == b.id and s.active,
          join: a in Attempt,
          on: a.id == s.attempt_id,
          where: b.organization_id == ^org and b.session_id == ^session_id and b.payment_hold,
          select: a,
          distinct: true
        )
      )

    Enum.reduce_while(attempts, :ok, fn attempt, :ok ->
      case Payments.release(attempt, DateTime.utc_now()) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  @doc false
  def correction_state(booking_id) do
    case allocation(booking_id) do
      {share, attempt} ->
        refunds =
          Repo.all(
            from(r in Refund,
              where:
                r.attempt_id == ^attempt.id and
                  (r.share_id == ^share.id or is_nil(r.share_id)),
              order_by: r.id
            )
          )

        %{
          share: share,
          attempt: attempt,
          refunds: refunds,
          decision: Repo.get_by(Decision, share_id: share.id),
          remaining: remaining(attempt, share)
        }

      nil ->
        nil
    end
  end

  @doc false
  def correction_available?(nil), do: true

  def correction_available?(state) do
    state.attempt.status not in [:pending, :review] and
      Enum.all?(state.refunds, &(&1.status not in [:pending, :review]))
  end

  @doc false
  def correct(nil, _, _, _, _), do: :ok

  def correct(_state, booking, :no_show, actor, reason),
    do: transition(booking, :no_show, :studio, actor, reason)

  def correct(state, booking, target, actor, reason) do
    with :ok <- supersede(state.decision, actor, reason) do
      if target == :completed and not Enum.any?(state.refunds, &(&1.status == :succeeded)),
        do: transition(booking, :completed, :studio, actor, reason),
        else: :ok
    end
  end

  defp supersede(%Decision{initiative: :no_show} = decision, actor, reason) do
    with {:ok, _} <-
           Repo.update(change(decision, status: :superseded, actor_id: actor, reason: reason),
             log: false
           ),
         do: :ok
  end

  defp supersede(_, _, _), do: :ok

  def allocation(booking_id, opts \\ []) do
    Repo.one(
      from(s in Share,
        join: a in Attempt,
        on: a.id == s.attempt_id,
        where: s.booking_id == ^booking_id and s.active,
        select: {s, a}
      ),
      opts
    )
  end

  def remaining(attempt, share) do
    share_reserved = reserved(from(r in Refund, where: r.share_id == ^share.id))
    attempt_reserved = reserved(from(r in Refund, where: r.attempt_id == ^attempt.id))
    max(0, min(share.amount_minor - share_reserved, attempt.amount_minor - attempt_reserved))
  end

  defp reserved(query) do
    Repo.one(
      from(r in query,
        where: r.status != :canceled,
        select: type(coalesce(sum(r.amount_minor), 0), :integer)
      )
    )
  end

  defp valid_reason?(reason),
    do:
      byte_size(reason) in 1..1000 and String.valid?(reason) and
        not String.contains?(reason, <<0>>) and String.trim(reason) != ""
end

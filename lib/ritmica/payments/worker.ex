defmodule Ritmica.Payments.Worker do
  @moduledoc false
  use Oban.Worker, queue: :payments, max_attempts: 20
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Ritmica.{Passes, Payments, Repo, ShiftCancellations}

  alias Ritmica.Payments.{
    Attempt,
    Fiscal,
    Inbox,
    Provider,
    Receipt,
    Refund,
    Refunds,
    Store,
    Transaction,
    YooKassa
  }

  def enqueue(kind, id, opts \\ []),
    do: %{"kind" => to_string(kind), "id" => id} |> new(opts) |> Oban.insert()

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"kind" => "payment", "id" => id}}) do
    attempt = Repo.get!(Attempt, id)

    with {:ok, attempt} <- Payments.expire(attempt),
         do: run(:payment, attempt, attempt)
  end

  def perform(%Oban.Job{args: %{"kind" => "refund", "id" => id}}) do
    refund = Repo.get!(Refund, id)
    run(:refund, refund, Repo.get!(Attempt, refund.attempt_id))
  end

  def perform(%Oban.Job{args: %{"kind" => "receipt", "id" => id}}) do
    receipt = Repo.get!(Receipt, id)
    run(:receipt, receipt, Repo.get!(Attempt, receipt.attempt_id))
  end

  def perform(%Oban.Job{args: %{"kind" => "expire", "id" => id}}) do
    case Payments.expire(Repo.get!(Attempt, id)) do
      {:ok, %{released_at: nil, status: status}} when status in [:pending, :review] ->
        {:snooze, 1}

      {:ok, _} ->
        :ok

      error ->
        error
    end
  end

  def perform(%Oban.Job{args: %{"kind" => "inbox", "id" => id}}),
    do: handle_inbox(Repo.get!(Inbox, id))

  def perform(%Oban.Job{args: %{"kind" => "visit", "id" => id}}), do: done(Passes.consume(id))

  def perform(%Oban.Job{args: %{"kind" => "shift", "id" => id}}),
    do: done(ShiftCancellations.process(id))

  defp run(_, %{status: status}, _) when status in [:succeeded, :canceled], do: :ok

  defp run(kind, row, attempt) do
    with {:ok, row} <- claim(kind, row, attempt) do
      case row do
        %{status: status} when status in [:succeeded, :canceled] -> :ok
        %{status: :review, external_id: nil} -> :ok
        row -> dispatch(kind, row, attempt)
      end
    end
  end

  defp claim(kind, row, attempt) do
    Transaction.transact(attempt.organization_id, fn ->
      current = Repo.get!(row.__struct__, row.id)
      now = DateTime.utc_now()

      cond do
        current.status in [:succeeded, :canceled] or current.external_id ->
          {:ok, current}

        kind == :payment and is_nil(current.dispatched_at) and
            (current.released_at ||
               (current.expires_at && DateTime.compare(now, current.expires_at) != :lt)) ->
          with {:ok, current} <- Payments.release(current, now),
               do: Repo.update(change(current, status: :canceled))

        is_nil(current.dispatched_at) ->
          Repo.update(change(current, dispatched_at: now))

        DateTime.diff(now, current.dispatched_at, :second) >= 86_300 ->
          Repo.update(change(current, status: :review))

        true ->
          {:ok, current}
      end
    end)
  end

  defp dispatch(kind, row, attempt) do
    store = Repo.get!(Store, attempt.store_id)
    provider = Provider.adapter(store)

    result =
      if row.external_id do
        provider.fetch(kind, store, row.external_id)
      else
        provider.create(kind, store, row.reference, payload(kind, row, attempt))
      end

    case result do
      {:ok, response} ->
        case settle(kind, row, attempt, response) do
          {:ok, %{status: status}} when status in [:succeeded, :canceled] -> :ok
          {:ok, _} -> {:snooze, 20}
          {:error, :provider_mismatch} -> {:snooze, 60}
          error -> error
        end

      {:error, :rejected} ->
        {:snooze, 120}

      {:error, _} ->
        {:snooze, 30}
    end
  end

  defp payload(:payment, attempt, _) do
    %{
      "amount" => YooKassa.amount(attempt.amount_minor, attempt.currency),
      "capture" => true,
      "confirmation" => %{"type" => "redirect", "return_url" => attempt.return_url},
      "description" => "Ritmica ##{attempt.id}",
      "metadata" => %{"ritmica_attempt" => attempt.reference}
    }
  end

  defp payload(:refund, refund, attempt) do
    %{
      "amount" => YooKassa.amount(refund.amount_minor, attempt.currency),
      "payment_id" => attempt.external_id,
      "description" => "Ritmica ##{refund.id}",
      "metadata" => %{"ritmica_refund" => refund.reference}
    }
  end

  defp payload(:receipt, receipt, _), do: receipt.payload

  defp settle(:payment, attempt, _, data), do: Payments.settle(attempt, data)
  defp settle(:refund, refund, attempt, data), do: Refunds.settle(refund, attempt, data)
  defp settle(:receipt, receipt, attempt, data), do: Fiscal.settle(receipt, attempt, data)

  defp handle_inbox(inbox) do
    store = Repo.get!(Store, inbox.store_id)

    case inbox.kind do
      :payment -> payment_event(inbox, store)
      :refund -> refund_event(inbox, store)
    end
  end

  defp payment_event(inbox, store) do
    with {:ok, payload} <- Provider.adapter(store).fetch(:payment, store, inbox.external_id),
         true <- payload["id"] == inbox.external_id,
         {:ok, reference} <- Ecto.UUID.cast(get_in(payload, ["metadata", "ritmica_attempt"])),
         %Attempt{} = attempt <- Repo.get_by(Attempt, store_id: store.id, reference: reference) do
      done(Payments.settle(attempt, payload))
    else
      false -> :ok
      :error -> :ok
      nil -> :ok
      {:error, :rejected} -> :ok
      error -> error
    end
  end

  defp refund_event(inbox, store) do
    with {:ok, payload} <- Provider.adapter(store).fetch(:refund, store, inbox.external_id),
         true <- payload["id"] == inbox.external_id,
         {:ok, reference} <- Ecto.UUID.cast(get_in(payload, ["metadata", "ritmica_refund"])),
         {refund, attempt} <-
           Repo.one(
             from(r in Refund,
               join: a in Attempt,
               on: a.id == r.attempt_id,
               where: a.store_id == ^store.id and r.reference == ^reference,
               select: {r, a}
             )
           ) do
      done(Refunds.settle(refund, attempt, payload))
    else
      false -> :ok
      :error -> :ok
      nil -> :ok
      {:error, :rejected} -> :ok
      error -> error
    end
  end

  defp done({:ok, _}), do: :ok
  defp done({:error, :provider_mismatch}), do: :ok
  defp done(error), do: error
end

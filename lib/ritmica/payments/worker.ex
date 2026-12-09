defmodule Ritmica.Payments.Worker do
  @moduledoc false
  use Oban.Worker, queue: :payments, max_attempts: 20
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Ritmica.{OrganizationStorage, Passes, Payments, Repo, ShiftCancellations}

  alias Ritmica.Payments.{
    Attempt,
    Fiscal,
    Inbox,
    Provider,
    Receipt,
    Refund,
    Refunds,
    ShiftCancellation,
    Store,
    Transaction,
    Visit,
    YooKassa
  }

  def enqueue(kind, id, opts \\ []),
    do: %{"kind" => to_string(kind), "id" => id} |> new(opts) |> Oban.insert()

  def enqueue(kind, id, organization_id, opts) when is_integer(organization_id),
    do:
      %{"kind" => to_string(kind), "id" => id, "organization_id" => organization_id}
      |> new(opts)
      |> Oban.insert()

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"organization_id" => org_id} = args}) do
    with {:ok, org_id} <- cast_organization_id(org_id),
         do: perform_scoped(org_id, args)
  end

  # Jobs queued before organization routing always refer to the legacy layout.
  def perform(%Oban.Job{args: args}), do: perform_legacy(args)

  defp perform_scoped(org_id, %{"kind" => "payment", "id" => id}) do
    with {:ok, attempt} <- scoped(org_id, fn -> Repo.get!(Attempt, id) end),
         {:ok, attempt} <- Payments.expire(attempt),
         do: run(:payment, attempt, attempt)
  end

  defp perform_scoped(org_id, %{"kind" => "refund", "id" => id}) do
    with {:ok, {refund, attempt}} <-
           scoped(org_id, fn ->
             refund = Repo.get!(Refund, id)
             {refund, Repo.get!(Attempt, refund.attempt_id)}
           end),
         do: run(:refund, refund, attempt)
  end

  defp perform_scoped(org_id, %{"kind" => "receipt", "id" => id}) do
    with {:ok, {receipt, attempt}} <-
           scoped(org_id, fn ->
             receipt = Repo.get!(Receipt, id)
             {receipt, Repo.get!(Attempt, receipt.attempt_id)}
           end),
         do: run(:receipt, receipt, attempt)
  end

  defp perform_scoped(org_id, %{"kind" => "expire", "id" => id}) do
    with {:ok, attempt} <- scoped(org_id, fn -> Repo.get!(Attempt, id) end) do
      case Payments.expire(attempt) do
        {:ok, %{released_at: nil, status: status}} when status in [:pending, :review] ->
          {:snooze, 1}

        {:ok, _} ->
          :ok

        error ->
          error
      end
    end
  end

  defp perform_scoped(org_id, %{"kind" => "inbox", "id" => id}) do
    with {:ok, {inbox, store}} <-
           scoped(org_id, fn ->
             inbox = Repo.get!(Inbox, id)
             {inbox, Repo.get!(Store, inbox.store_id)}
           end),
         do: handle_inbox(inbox, store)
  end

  defp perform_scoped(org_id, %{"kind" => "visit", "id" => id}),
    do: organization_job(org_id, fn -> Passes.consume(id) end)

  defp perform_scoped(org_id, %{"kind" => "shift", "id" => id}),
    do: organization_job(org_id, fn -> ShiftCancellations.process(id) end)

  defp perform_scoped(_, _), do: {:discard, :unsupported_job}

  defp scoped(organization_id, callback) do
    case OrganizationStorage.for_organization(organization_id, fn context ->
           Repo.with_organization(context, fn -> {:ok, callback.()} end)
         end) do
      {:ok, value} -> {:ok, value}
      {:error, :organization_paused} -> {:snooze, 60}
      {:error, :unsupported_organization_schema} -> {:snooze, 60}
      error -> error
    end
  end

  defp perform_legacy(%{"kind" => kind, "id" => id} = args) do
    case legacy_organization_id(kind, id) do
      {:ok, organization_id} -> perform_scoped(organization_id, args)
      :error -> {:cancel, :legacy_job_row_missing}
    end
  end

  defp legacy_organization_id("payment", id), do: row_organization(Attempt, id)
  defp legacy_organization_id("refund", id), do: row_organization(Refund, id)
  defp legacy_organization_id("receipt", id), do: row_organization(Receipt, id)
  defp legacy_organization_id("expire", id), do: row_organization(Attempt, id)
  defp legacy_organization_id("inbox", id), do: row_organization(Inbox, id)
  defp legacy_organization_id("visit", id), do: row_organization(Visit, id)
  defp legacy_organization_id("shift", id), do: row_organization(ShiftCancellation, id)
  defp legacy_organization_id(_, _), do: :error

  defp row_organization(schema, id) do
    case Repo.get(schema, id, prefix: "public") do
      %{organization_id: organization_id} -> {:ok, organization_id}
      nil -> :error
    end
  end

  defp organization_job(organization_id, callback) do
    case OrganizationStorage.run(organization_id, callback) do
      {:error, :organization_paused} -> {:snooze, 60}
      {:error, :unsupported_organization_schema} -> {:snooze, 60}
      result -> done(result)
    end
  end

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
    with {:ok, store} <-
           scoped(attempt.organization_id, fn -> Repo.get!(Store, attempt.store_id) end) do
      dispatch_with_store(kind, row, attempt, store)
    end
  end

  defp dispatch_with_store(kind, row, attempt, store) do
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

  defp handle_inbox(inbox, store) do
    case inbox.kind do
      :payment -> payment_event(inbox, store)
      :refund -> refund_event(inbox, store)
    end
  end

  defp payment_event(inbox, store) do
    with {:ok, payload} <- Provider.adapter(store).fetch(:payment, store, inbox.external_id),
         true <- payload["id"] == inbox.external_id,
         {:ok, reference} <- Ecto.UUID.cast(get_in(payload, ["metadata", "ritmica_attempt"])),
         {:ok, %Attempt{} = attempt} <-
           scoped(inbox.organization_id, fn ->
             Repo.get_by(Attempt, store_id: store.id, reference: reference)
           end) do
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
         {:ok, {%Refund{} = refund, %Attempt{} = attempt}} <-
           scoped(inbox.organization_id, fn ->
             Repo.one(
               from(r in Refund,
                 join: a in Attempt,
                 on: a.id == r.attempt_id,
                 where: a.store_id == ^store.id and r.reference == ^reference,
                 select: {r, a}
               )
             )
           end) do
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

  defp cast_organization_id(value) when is_integer(value) and value > 0, do: {:ok, value}

  defp cast_organization_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} when id > 0 -> {:ok, id}
      _ -> {:error, :organization_required}
    end
  end

  defp cast_organization_id(_), do: {:error, :organization_required}
end

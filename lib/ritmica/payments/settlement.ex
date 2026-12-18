defmodule Ritmica.Payments.Settlement do
  @moduledoc false

  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Passes, Repo}
  alias Ritmica.Payments.{Attempt, Fiscal, Queries, Refunds, Share, Store, Transaction, YooKassa}
  alias Ritmica.VisitFacts

  @doc false
  def settle(attempt, payload) do
    Transaction.transact(attempt.organization_id, fn ->
      current = Repo.get!(Attempt, attempt.id)
      with :ok <- verify_payment(current, payload), do: reconcile_payment(current, payload)
    end)
  end

  defp verify_payment(attempt, payload) do
    store = Repo.get!(Store, attempt.store_id)
    external = payload["id"]

    if YooKassa.valid_id?(external) and attempt.external_id in [nil, external] and
         payload["status"] in ["pending", "waiting_for_capture", "succeeded", "canceled"] and
         payload["test"] == (store.mode == :test) and
         get_in(payload, ["recipient", "account_id"]) == store.account_ref and
         get_in(payload, ["metadata", "ritmica_attempt"]) == attempt.reference and
         YooKassa.matches_amount?(payload["amount"], attempt.amount_minor, attempt.currency),
       do: :ok,
       else: {:error, :provider_mismatch}
  end

  defp reconcile_payment(%Attempt{status: status} = attempt, _)
       when status in [:succeeded, :canceled],
       do: {:ok, attempt}

  defp reconcile_payment(attempt, payload) do
    now = DateTime.utc_now()
    deadline_passed = attempt.release_at && DateTime.compare(now, attempt.release_at) != :lt
    booking_started = attempt.kind == :reserve and any_started?(attempt, now)
    release? = deadline_passed || booking_started || payload["status"] == "canceled"

    with {:ok, attempt} <- if(release?, do: release(attempt, now), else: {:ok, attempt}),
         {:ok, attempt} <-
           Repo.update(
             change(attempt,
               external_id: payload["id"],
               checkout_url: checkout_url(payload, attempt.checkout_url)
             )
           ) do
      case payload["status"] do
        "succeeded" -> succeed(attempt)
        "canceled" -> Repo.update(change(attempt, status: :canceled))
        _ -> {:ok, attempt}
      end
    end
  end

  defp checkout_url(payload, existing) do
    case get_in(payload, ["confirmation", "confirmation_url"]) do
      url when is_binary(url) ->
        case URI.parse(url) do
          %URI{scheme: "https", host: host, userinfo: nil} when is_binary(host) -> url
          _ -> existing
        end

      _ ->
        existing
    end
  end

  def expire(attempt) do
    Transaction.transact(attempt.organization_id, fn ->
      current = Repo.get!(Attempt, attempt.id)
      now = DateTime.utc_now()

      if (current.status in [:pending, :review] and current.release_at) &&
           DateTime.compare(now, current.release_at) != :lt,
         do: release(current, now),
         else: {:ok, current}
    end)
  end

  @doc false
  def release(%Attempt{released_at: nil} = attempt, now) do
    with :ok <- VisitFacts.finish_hold(booking_ids(attempt), :release),
         {:ok, updated} <- Repo.update(change(attempt, released_at: now)) do
      Repo.update_all(from(s in Share, where: s.attempt_id == ^attempt.id), set: [active: false])
      {:ok, updated}
    end
  end

  def release(attempt, _), do: {:ok, attempt}

  def succeed(attempt) do
    with {:ok, attempt} <- Repo.update(change(attempt, status: :succeeded)),
         {:ok, _} <- Transaction.cash_entry(attempt, nil),
         {:ok, _} <- Fiscal.charge(attempt),
         :ok <- fulfill(attempt) do
      {:ok, attempt}
    end
  end

  defp fulfill(%Attempt{released_at: at} = attempt) when not is_nil(at) do
    with {:ok, _} <- Refunds.late(attempt), do: :ok
  end

  defp fulfill(%Attempt{kind: :reserve} = attempt),
    do: VisitFacts.finish_hold(booking_ids(attempt), :confirm)

  defp fulfill(%Attempt{kind: :package} = attempt), do: Passes.fulfill_sale(attempt)
  defp fulfill(attempt), do: Refunds.settle_cancelled_link(attempt)

  defp booking_ids(attempt), do: Enum.map(Queries.shares(attempt), & &1.booking_id)

  defp any_started?(attempt, now) do
    Repo.exists?(
      from(s in Share,
        join: b in subquery(VisitFacts.bookings()),
        on: b.id == s.booking_id,
        where: s.attempt_id == ^attempt.id and b.starts_at <= ^now
      )
    )
  end
end

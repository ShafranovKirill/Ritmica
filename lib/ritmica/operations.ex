defmodule Ritmica.Operations do
  @moduledoc "Diagnostics for an operator running the release."
  import Ecto.Query

  alias Ritmica.{Repo, Scheduling}
  alias Ritmica.Operations.{Delivery, Import}
  alias Ritmica.Operations.Recipient
  alias Ritmica.Operations.{Attempt, Receipt, Refund}

  def snapshot(now \\ DateTime.utc_now()) do
    %{
      queues: queues(now),
      oldest_unsettled_payment: oldest_unsettled(now),
      provider_work: %{
        payment_review: count(Attempt, [:review]),
        refund_review: count(Refund, [:review]),
        receipt_review: count(Receipt, [:review]),
        metrica_failed: count(Delivery, [:failed, :unknown]),
        direct_failed: count(Import, [:failed]),
        marketing_failed: count(Recipient, [:failed, :unknown])
      }
    }
  end

  def measure_availability(slug, branch, service, %Date{} = day, samples)
      when is_integer(samples) and samples in 1..100 do
    timings =
      for _ <- 1..samples do
        {us, result} = :timer.tc(Scheduling, :public_availability, [slug, branch, service, day])
        {us, match?({:ok, _}, result)}
      end

    sorted = timings |> Enum.map(&elem(&1, 0)) |> Enum.sort()

    %{
      count: samples,
      successes: Enum.count(timings, &elem(&1, 1)),
      p50_us: Enum.at(sorted, div(samples * 50 + 99, 100) - 1),
      p95_us: Enum.at(sorted, div(samples * 95 + 99, 100) - 1),
      max_us: List.last(sorted)
    }
  end

  defp queues(now) do
    Repo.all(
      from(j in Oban.Job,
        group_by: [j.queue, j.state],
        select:
          {j.queue, j.state, count(j.id),
           filter(
             min(j.scheduled_at),
             j.state in ["available", "retryable", "scheduled"] and j.scheduled_at <= ^now
           )}
      )
    )
    |> Enum.map(fn {queue, state, count, oldest} ->
      %{queue: queue, state: state, count: count, oldest_due_seconds: age(oldest, now)}
    end)
  end

  defp oldest_unsettled(now) do
    Repo.one(
      from(a in Attempt,
        where: a.kind != :cash and a.status in [:pending, :review],
        order_by: [a.inserted_at, a.id],
        limit: 1,
        select: {a.organization_id, a.id, a.inserted_at}
      )
    )
    |> case do
      {org, id, at} -> %{organization_id: org, attempt_id: id, age_seconds: age(at, now)}
      nil -> nil
    end
  end

  defp count(schema, statuses),
    do: Repo.one(from(row in schema, where: row.status in ^statuses, select: count(row.id)))

  defp age(nil, _), do: nil
  defp age(at, now), do: DateTime.diff(now, at)
end

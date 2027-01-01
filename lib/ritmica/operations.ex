defmodule Ritmica.Operations do
  @moduledoc "Diagnostics for an operator running the release."
  import Ecto.Query

  alias Ritmica.{OrganizationStorage, Repo, Scheduling}
  alias Ritmica.Operations.{Coverage, Delivery, Import}
  alias Ritmica.Operations.Recipient
  alias Ritmica.Operations.{Attempt, Receipt, Refund}

  def snapshot(now \\ DateTime.utc_now()) do
    %{
      queues: queues(now),
      oldest_unsettled_payment: oldest_unsettled(now),
      provider_work: provider_work(nil)
    }
  end

  @type payment :: %{
          organization_id: pos_integer(),
          attempt_id: pos_integer(),
          inserted_at: DateTime.t(),
          age_seconds: integer()
        }
  @type local :: %{
          organization_id: pos_integer(),
          source: :studio | :legacy,
          schema_version: pos_integer() | nil,
          provider_work: %{atom() => non_neg_integer()},
          oldest_unsettled_payment: payment() | nil
        }

  @doc "Trusted operator entry. Reads only the locked route, including on shared storage."
  @spec company_snapshot(pos_integer(), DateTime.t()) ::
          {:ok, local()}
          | {:error,
             :not_found
             | :organization_required
             | :unsupported_organization_schema
             | :storage_unavailable
             | :connection_unavailable}
  def company_snapshot(id, now \\ DateTime.utc_now()) do
    OrganizationStorage.for_organization(id, fn context ->
      work = provider_work(context)
      payment = oldest_unsettled(now, context)

      Ritmica.Operations.Relations.rows(
        List.wrap(payment),
        :unsettled_payment,
        {:company, id},
        :attempt,
        & &1.attempt_id
      )

      {:ok,
       %{
         organization_id: id,
         source: context.source,
         schema_version: context.schema_version,
         provider_work: work,
         oldest_unsettled_payment: payment
       }}
    end)
  rescue
    Postgrex.Error -> {:error, :storage_unavailable}
    DBConnection.ConnectionError -> {:error, :connection_unavailable}
  end

  defp provider_work(context) do
    %{
      payment_review: payment_review(context),
      refund_review: count(context, Refund, [:review]),
      receipt_review: count(context, Receipt, [:review]),
      metrica_failed: count(context, Delivery, [:failed, :unknown]),
      direct_failed: count(context, Import, [:failed]),
      marketing_failed: count(context, Recipient, [:failed, :unknown])
    }
  end

  @type coverage :: %{
          expected: non_neg_integer(),
          checked: non_neg_integer(),
          skipped: non_neg_integer(),
          upper_id: non_neg_integer(),
          errors: %{pos_integer() => atom() | String.t()},
          complete: boolean(),
          missing_before_read: non_neg_integer(),
          routes: %{pos_integer() => {:legacy | :studio, pos_integer() | nil}}
        }
  @type summary :: %{
          started_at: DateTime.t(),
          finished_at: DateTime.t(),
          coverage: coverage(),
          queues: [map()],
          provider_work: %{atom() => non_neg_integer()} | nil,
          oldest_unsettled_payment: payment() | nil
        }

  @doc """
  Trusted release console only. Each company has its own read transaction.
  Retry by starting a new pass. Totals cover verified routes only. Global
  database failures abort the pass, and incomplete coverage blocks release.
  """
  @spec full_snapshot(1..100) :: summary()
  def full_snapshot(size \\ 50) when size in 1..100 do
    now = DateTime.utc_now()
    queues = queues(now)
    {coverage, rows} = scan(Coverage.start(), size, now)

    oldest =
      rows
      |> Enum.map(& &1.oldest_unsettled_payment)
      |> Enum.reject(&is_nil/1)
      |> Enum.min_by(
        &{DateTime.to_unix(&1.inserted_at, :microsecond), &1.organization_id, &1.attempt_id},
        fn -> nil end
      )

    totals =
      Enum.reduce(rows, nil, fn row, acc ->
        if acc,
          do: Map.merge(acc, row.provider_work, fn _, a, b -> a + b end),
          else: row.provider_work
      end)

    %{
      started_at: now,
      finished_at: DateTime.utc_now(),
      coverage: coverage,
      queues: queues,
      oldest_unsettled_payment: oldest,
      provider_work: totals
    }
  end

  defp scan(state, size, now) do
    case Coverage.page(state, size, &company_snapshot(&1, now)) do
      {:more, next} -> scan(next, size, now)
      {:done, result} -> result
    end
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

  defp oldest_unsettled(now, context \\ nil) do
    Repo.one(
      from(a in scoped(context, Attempt),
        where: a.kind != :cash and a.status in [:pending, :review],
        order_by: [a.inserted_at, a.id],
        limit: 1,
        select: {a.organization_id, a.id, a.inserted_at}
      )
    )
    |> case do
      {org, id, at} ->
        result = %{organization_id: org, attempt_id: id, age_seconds: age(at, now)}
        if context, do: Map.put(result, :inserted_at, at), else: result

      nil ->
        nil
    end
  end

  defp scoped(nil, schema), do: schema
  defp scoped(context, schema), do: OrganizationStorage.scope(context, schema)

  # Preserve the historical snapshot counter while excluding cash from operator passes.
  defp payment_review(nil), do: count(nil, Attempt, [:review])

  defp payment_review(context) do
    Repo.one(
      from(a in scoped(context, Attempt),
        where: a.status == :review and a.kind != :cash,
        select: count(a.id)
      )
    )
  end

  defp count(context, schema, statuses),
    do:
      Repo.one(
        from(row in scoped(context, schema),
          where: row.status in ^statuses,
          select: count(row.id)
        )
      )

  defp age(nil, _), do: nil
  defp age(at, now), do: DateTime.diff(now, at)
end

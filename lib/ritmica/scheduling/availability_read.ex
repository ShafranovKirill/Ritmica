defmodule Ritmica.Scheduling.AvailabilityRead do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Scheduling.{AvailabilityBuild, AvailabilityScope, Calendar, Window}

  def policy(org),
    do: Application.get_env(:ritmica, :availability_rollout, %{}) |> Map.get(org, %{})

  def period(branch, people, days, consumer) do
    direct = fn -> Calendar.period_windows(branch, people, days, 0) end
    policy = policy(branch.organization_id)
    mode = Map.get(policy, consumer)

    if mode in [:shadow, :pilot] and policy[:registration] != false and people != [] and
         branch.schedule_mode in [:master, :pro] do
      compare(branch, people, days, consumer, mode, direct)
    else
      direct.()
    end
  end

  defp compare(branch, people, days, consumer, mode, direct) do
    expected = for id <- people, day <- days, do: {id, day}
    start = System.monotonic_time()
    snapshot = ready(branch, people, days) |> Map.take(expected)
    cached = Map.new(snapshot, fn {key, {_, value}} -> {key, value} end)
    missing = Enum.reject(expected, &Map.has_key?(cached, &1))
    started = System.monotonic_time()
    reference = if mode == :shadow, do: direct.()
    middle = System.monotonic_time()

    {partial, windows} =
      case missing do
        [] ->
          {left, _} = Calendar.bounds(days.first, branch)
          {_, right} = Calendar.bounds(days.last, branch)
          {%{}, Window.overlapping(branch, people, {left, right})}

        _ ->
          branch |> Calendar.period_facts(people, days, 0) |> Calendar.calculate(missing)
      end

    candidate = {Map.merge(Map.take(partial, missing), cached), windows}

    {outcome, result} =
      cond do
        snapshot != ready(branch, people, days) |> Map.take(expected) -> {:unstable, direct.()}
        reference && reference != candidate -> {:mismatch, direct.()}
        mode == :shadow -> {:equal, reference}
        true -> {:pilot, candidate}
      end

    :telemetry.execute(
      [:ritmica, :scheduling, :rollout],
      %{
        hits: map_size(cached),
        misses: length(missing),
        direct: middle - started,
        candidate: System.monotonic_time() - middle + (started - start)
      },
      %{mode: mode, consumer: consumer, outcome: outcome}
    )

    result
  end

  defp ready(branch, people, days) do
    query =
      from(d in AvailabilityBuild,
        join: c in AvailabilityScope,
        on:
          c.organization_id == d.organization_id and is_nil(c.branch_id) and
            is_nil(c.performer_id),
        join: b in AvailabilityScope,
        on:
          b.organization_id == d.organization_id and b.branch_id == d.branch_id and
            is_nil(b.performer_id),
        join: r in AvailabilityScope,
        on:
          r.organization_id == d.organization_id and r.branch_id == d.branch_id and
            r.performer_id == d.performer_id,
        where:
          d.organization_id == ^branch.organization_id and d.branch_id == ^branch.id and
            d.performer_id in ^people and d.day >= ^days.first and d.day <= ^days.last and
            d.format_version == 2 and not is_nil(d.built_at) and is_nil(d.pending_since) and
            d.built_generation == d.generation and d.built_revision == d.revision and
            d.company_generation == c.generation and d.company_revision == c.revision and
            d.branch_generation == b.generation and d.branch_revision == b.revision and
            d.rule_generation == r.generation and d.rule_revision == r.revision,
        select:
          {d.performer_id, d.day,
           {d.generation, d.revision, d.company_generation, d.company_revision,
            d.branch_generation, d.branch_revision, d.rule_generation, d.rule_revision},
           d.working, d.breaks, d.free}
      )

    for {id, date, version, w, b, f} <- Repo.all(query, prefix: Ecto.get_meta(branch, :prefix)),
        working = decode(w),
        breaks = decode(b),
        free = decode(f),
        into: %{},
        do: {{id, date}, {version, %{working: working, breaks: breaks, free: free}}}
  end

  defp decode(rows) when is_list(rows) do
    spans =
      for %{"from" => a, "to" => b} <- rows, is_integer(a) and is_integer(b) and a < b, do: {a, b}

    if length(spans) == length(rows), do: spans
  end

  defp decode(_), do: nil
end

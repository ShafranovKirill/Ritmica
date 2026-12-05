defmodule Ritmica.Scheduling.Projection do
  @moduledoc false
  use Oban.Worker,
    unique: [period: :infinity, states: [:available, :scheduled, :executing, :retryable]]

  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.Repo
  alias Ritmica.Organizations.Branch
  alias Ritmica.Scheduling.{Calendar, Scope}

  schema "availability_days" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:day, :date)
    field(:revision, :integer, default: 1)
    field(:projected_revision, :integer)
    field(:intervals, {:array, :map})
  end

  def read(branch, performer_id, day) do
    keys = %{
      organization_id: branch.organization_id,
      branch_id: branch.id,
      performer_id: performer_id,
      day: day
    }

    row = Repo.get_by(__MODULE__, keys) || register(keys)

    case row do
      %{revision: same, projected_revision: same, intervals: intervals} ->
        Enum.map(intervals, fn %{"from" => from, "to" => to} -> {from, to} end)

      _ ->
        Calendar.free(branch, performer_id, day)
    end
  end

  def read_window(_, [], _), do: %{}

  def read_window(branch, performers, days) do
    keys = for performer <- Enum.sort(performers), day <- days, do: {performer, day}
    {cached, missing, _} = window_data(branch, performers, days, keys)

    :telemetry.execute([:ritmica, :scheduling, :projection], %{
      hits: map_size(cached),
      misses: length(missing)
    })

    if missing == [] do
      cached
    else
      # Only a rebuilding reader needs performer locks. Other readers wait
      # for the same branch calculation and recheck the published revisions.
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
        "booking-week:#{branch.id}"
      ])

      case window_data(branch, performers, days, keys) do
        {cached, [], _} ->
          cached

        {_, _, _} ->
          Scope.lock_performers(branch.organization_id, performers, :read)
          {cached, missing, rows} = window_data(branch, performers, days, keys)
          fill_window(branch, days, cached, missing, rows)
      end
    end
  end

  defp window_data(branch, performers, %Date.Range{first: first, last: last}, keys) do
    rows =
      Repo.all(
        from(p in __MODULE__,
          where:
            p.organization_id == ^branch.organization_id and p.branch_id == ^branch.id and
              p.performer_id in ^performers and p.day >= ^first and p.day <= ^last
        )
      )
      |> Map.new(&{{&1.performer_id, &1.day}, &1})

    {fresh, missing} =
      Enum.split_with(keys, fn key ->
        case rows[key] do
          %{revision: same, projected_revision: same, intervals: intervals}
          when is_list(intervals) ->
            true

          _ ->
            false
        end
      end)

    cached =
      Map.new(fresh, fn key ->
        {key, Enum.map(rows[key].intervals, fn %{"from" => from, "to" => to} -> {from, to} end)}
      end)

    {cached, missing, rows}
  end

  defp fill_window(_, _, cached, [], _), do: cached

  defp fill_window(branch, days, cached, missing, rows) do
    started = System.monotonic_time()
    computed = Calendar.free_windows(branch, Enum.uniq(Enum.map(missing, &elem(&1, 0))), days)

    new_rows =
      for {performer, day} = key <- missing do
        revision = if rows[key], do: rows[key].revision, else: 1

        %{
          organization_id: branch.organization_id,
          branch_id: branch.id,
          performer_id: performer,
          day: day,
          revision: revision,
          projected_revision: revision,
          intervals: Enum.map(computed[key], fn {from, to} -> %{"from" => from, "to" => to} end)
        }
      end

    # Schedule mutations take exclusive locks and bump the relevant revisions.
    # An old snapshot must never overwrite a newer revision.
    update_current =
      from(p in __MODULE__,
        where: p.revision == fragment("EXCLUDED.revision"),
        update: [
          set: [
            projected_revision: fragment("EXCLUDED.projected_revision"),
            intervals: fragment("EXCLUDED.intervals")
          ]
        ]
      )

    Repo.insert_all(__MODULE__, new_rows,
      on_conflict: update_current,
      conflict_target: [:organization_id, :branch_id, :performer_id, :day]
    )

    :telemetry.execute([:ritmica, :scheduling, :projection_rebuild], %{
      days: length(missing),
      duration: System.monotonic_time() - started
    })

    Map.merge(cached, Map.take(computed, missing))
  end

  defp register(keys) do
    case Repo.insert_all(__MODULE__, [keys], on_conflict: :nothing, returning: true) do
      {1, [row]} ->
        enqueue(row)
        row

      {0, []} ->
        Repo.get_by!(__MODULE__, keys)
    end
  end

  def invalidate_branch(branch_id) do
    bump(from(p in __MODULE__, where: p.branch_id == ^branch_id))
  end

  def invalidate_rules(rules) do
    filter =
      Enum.reduce(rules, dynamic(false), fn rule, acc ->
        dates =
          case rule.day do
            nil ->
              next = rem(rule.weekday, 7) + 1

              dynamic(
                [p],
                fragment("extract(isodow from ?) IN (?, ?)", p.day, ^rule.weekday, ^next)
              )

            day ->
              dynamic([p], p.day in ^[day, Date.add(day, 1)])
          end

        dynamic(
          [p],
          ^acc or
            (p.branch_id == ^rule.branch_id and p.performer_id == ^rule.performer_id and ^dates)
        )
      end)

    bump(from(p in __MODULE__, where: ^filter))
  end

  def invalidate_spans([]), do: :ok

  def invalidate_spans(spans) do
    filter =
      Enum.reduce(spans, dynamic(false), fn span, acc ->
        %{organization_id: org, performer_id: performer, starts_at: from, ends_at: to} = span

        dynamic(
          [p, b],
          ^acc or
            (p.organization_id == ^org and p.performer_id == ^performer and
               p.day >=
                 fragment(
                   "timezone(?, ? AT TIME ZONE 'UTC')::date",
                   b.time_zone,
                   type(^from, :utc_datetime_usec)
                 ) and
               p.day <=
                 fragment(
                   "timezone(?, (? - interval '1 microsecond') AT TIME ZONE 'UTC')::date",
                   b.time_zone,
                   type(^to, :utc_datetime_usec)
                 ))
        )
      end)

    bump(from(p in __MODULE__, join: b in Branch, on: b.id == p.branch_id, where: ^filter))
  end

  defp bump(query) do
    # Stable row order across bookings spanning multiple sessions, days or branches.
    ids =
      Repo.all(
        from(p in query, order_by: p.id, lock: fragment("FOR UPDATE OF ?", p), select: p.id)
      )

    {_, rows} =
      Repo.update_all(from(p in __MODULE__, where: p.id in ^ids, select: p), inc: [revision: 1])

    Enum.each(rows, &enqueue/1)
    :ok
  end

  defp enqueue(row) do
    {:ok, _} = %{id: row.id, revision: row.revision} |> new() |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"id" => id, "revision" => revision}}) do
    case Repo.get(__MODULE__, id) do
      %{revision: ^revision, projected_revision: projected} = row when projected != revision ->
        with {:ok, intervals} <- snapshot(row), do: publish(id, revision, intervals)

      _ ->
        :ok
    end
  end

  defp snapshot(row) do
    Repo.transact(fn ->
      with {:ok, branch} <- Scope.branch(:system, row.organization_id, row.branch_id) do
        Scope.lock_performers(row.organization_id, [row.performer_id], :read)
        {:ok, Calendar.free(branch, row.performer_id, row.day)}
      end
    end)
  end

  @doc false
  def publish(id, revision, intervals) do
    intervals = Enum.map(intervals, fn {from, to} -> %{"from" => from, "to" => to} end)

    Repo.update_all(from(p in __MODULE__, where: p.id == ^id and p.revision == ^revision),
      set: [projected_revision: revision, intervals: intervals]
    )

    :ok
  end
end

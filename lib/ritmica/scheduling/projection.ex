defmodule Ritmica.Scheduling.Projection do
  @moduledoc false
  use Oban.Worker,
    unique: [period: :infinity, states: [:available, :scheduled, :executing, :retryable]]

  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.{OrganizationStorage, Repo}
  alias Ritmica.Scheduling.{AvailabilityScope, Calendar, Scope}

  schema "availability_days" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:day, :date)
    field(:revision, :integer, default: 1)
    field(:generation, Ecto.UUID)
    field(:built_revision, :integer)
    field(:claim, Ecto.UUID)
    field(:claim_until, :utc_datetime_usec)
    field(:pending_since, :utc_datetime_usec)
    field(:projected_revision, :integer)
    field(:intervals, {:array, :map})
  end

  def read(%{schedule_mode: mode} = branch, performer, day) when mode in [:pro, :master],
    do: Calendar.free(branch, performer, day)

  def read(branch, performer_id, day) do
    keys = %{
      organization_id: branch.organization_id,
      branch_id: branch.id,
      performer_id: performer_id,
      day: day
    }

    prefix = Ecto.get_meta(branch, :prefix)
    row = Repo.get_by(__MODULE__, keys, prefix: prefix) || register(keys, prefix)

    case row do
      %{revision: same, projected_revision: same, intervals: intervals} ->
        Enum.map(intervals, fn %{"from" => from, "to" => to} -> {from, to} end)

      _ ->
        Calendar.free(branch, performer_id, day)
    end
  end

  def read_window(branch, performers, days, opts \\ [])
  def read_window(_, [], _, _), do: %{}

  def read_window(%{schedule_mode: mode} = branch, performers, days, _)
      when mode in [:pro, :master],
      do: Calendar.free_windows(branch, performers, days)

  def read_window(branch, performers, days, opts) do
    keys = for performer <- Enum.sort(performers), day <- days, do: {performer, day}
    {cached, missing, rows} = window_data(branch, performers, days, keys)

    :telemetry.execute([:ritmica, :scheduling, :projection], %{
      hits: map_size(cached),
      misses: length(missing)
    })

    cond do
      missing == [] ->
        cached

      opts[:performers_locked?] ->
        # Taking the branch advisory lock after performer locks would reverse
        # the order used by readers that rebuild the weekly projection.
        fill_window(branch, days, cached, missing, rows)

      true ->
        # Only a rebuilding reader needs performer locks. Other readers wait
        # for the same branch calculation and recheck the published revisions.
        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
          "booking-week:#{branch.organization_id}:#{branch.id}"
        ])

        case window_data(branch, performers, days, keys) do
          {cached, [], _} ->
            cached

          {_, _, _} ->
            Scope.lock_performers(branch.organization_id, performers, :read,
              prefix: Ecto.get_meta(branch, :prefix)
            )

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
        ),
        prefix: Ecto.get_meta(branch, :prefix)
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
      prefix: Ecto.get_meta(branch, :prefix),
      on_conflict: update_current,
      conflict_target: [:organization_id, :branch_id, :performer_id, :day]
    )

    :telemetry.execute([:ritmica, :scheduling, :projection_rebuild], %{
      days: length(missing),
      duration: System.monotonic_time() - started
    })

    Map.merge(cached, Map.take(computed, missing))
  end

  defp register(keys, prefix) do
    case Repo.insert_all(__MODULE__, [keys],
           prefix: prefix,
           on_conflict: :nothing,
           returning: true
         ) do
      {1, [row]} ->
        enqueue(row)
        row

      {0, []} ->
        Repo.get_by!(__MODULE__, keys, prefix: prefix)
    end
  end

  @doc "Register before taking a calculation snapshot. Existing ready days stay untouched."
  @spec register_day(pos_integer(), pos_integer(), pos_integer(), Date.t()) ::
          {:ok, :registered} | {:error, term()}
  def register_day(org, branch, performer, %Date{} = day) do
    if Ritmica.Scheduling.AvailabilityRead.policy(org)[:registration] == false do
      {:error, :disabled}
    else
      register_active(org, branch, performer, day)
    end
  end

  defp register_active(org, branch, performer, day) do
    OrganizationStorage.run(org, fn ->
      with {:ok, location} <- Scope.branch(:system, org, branch, :read),
           [_] <- Scope.lock_performers(org, [performer], :read),
           true <- Scope.assigned?(location, performer) do
        AvailabilityScope.ensure(org, branch, performer)
        registration_lock([{org, performer}], :register)

        row = %{
          organization_id: org,
          branch_id: branch,
          performer_id: performer,
          day: day,
          generation: Ecto.UUID.generate(),
          pending_since: DateTime.utc_now()
        }

        company =
          Repo.one!(
            from(c in AvailabilityScope,
              where: c.organization_id == ^org and is_nil(c.branch_id) and is_nil(c.performer_id),
              select: c.generation
            )
          )

        upgrade =
          from(p in Ritmica.Scheduling.AvailabilityBuild,
            where:
              p.company_generation != ^company or is_nil(p.generation) or
                (is_nil(p.pending_since) and is_nil(p.built_revision)),
            update: [
              set: [
                generation: fragment("COALESCE(?, EXCLUDED.generation)", p.generation),
                pending_since: fragment("COALESCE(?, EXCLUDED.pending_since)", p.pending_since)
              ]
            ]
          )

        case Repo.insert_all(Ritmica.Scheduling.AvailabilityBuild, [row],
               on_conflict: upgrade,
               conflict_target: [:organization_id, :branch_id, :performer_id, :day]
             ) do
          {1, _} -> AvailabilityScope.signal(org, branch)
          _ -> :ok
        end

        {:ok, :registered}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  # Releases (including payment expiry) need not hold a performer row lock.
  # Shared writers never block each other. Registration takes one exclusive key.
  defp registration_lock(ids, mode) do
    fun = if mode == :register, do: "pg_advisory_xact_lock", else: "pg_advisory_xact_lock_shared"

    Repo.query!(
      "SELECT #{fun}(hashtextextended(id,0)) FROM unnest($1::text[]) AS id",
      [for({org, person} <- Enum.uniq(ids), do: "availability:#{org}:#{person}")]
    )
  end

  def invalidate_branch(branch) do
    opts = [prefix: Ecto.get_meta(branch, :prefix) || Repo.organization_prefix()]
    AvailabilityScope.change(branch.organization_id, branch.id, nil, opts)
    # Only the classic reader still trusts projected_revision without a parent version.
    {:ok, current} = Scope.branch(:system, branch.organization_id, branch.id, :read, opts)

    if is_nil(current.schedule_mode) do
      bump(
        from(p in __MODULE__,
          where:
            p.organization_id == ^branch.organization_id and
              p.branch_id == ^branch.id
        ),
        opts,
        false
      )
    end

    AvailabilityScope.signal(branch.organization_id, branch.id)
  end

  def invalidate_rules(rules, mode \\ nil) do
    # Recurrences also cover days that have not yet been registered.
    pairs =
      rules
      |> Enum.filter(&is_nil(&1.day))
      |> Enum.map(&{&1.organization_id, &1.branch_id, &1.performer_id})
      |> Enum.uniq()
      |> Enum.sort()

    Enum.each(pairs, fn {org, branch, person} -> AvailabilityScope.change(org, branch, person) end)

    # Classic readers only understand D. Configured calendars compare R instead.
    dated = if mode, do: Enum.reject(rules, &is_nil(&1.day)), else: rules
    :ok = bump_rules(dated)

    for {org, branch} <- Enum.uniq(Enum.map(pairs, fn {o, b, _} -> {o, b} end)) do
      AvailabilityScope.signal(org, branch)
    end

    :ok
  end

  defp bump_rules([]), do: :ok

  defp bump_rules(rules) do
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
            (p.organization_id == ^rule.organization_id and p.branch_id == ^rule.branch_id and
               p.performer_id == ^rule.performer_id and ^dates)
        )
      end)

    bump(from(p in __MODULE__, where: ^filter))
  end

  def invalidate_windows(windows), do: invalidate_physical(windows, true)

  # Nested commands run synchronously in the same routed transaction. Flush the
  # union before returning success and discard it on errors or rollback.
  @batch {__MODULE__, :spans}
  def batch(fun) do
    if Process.get(@batch) do
      fun.()
    else
      Process.put(@batch, [])

      try do
        result = fun.()

        if result == :ok or match?({:ok, _}, result) do
          :ok = flush(Process.get(@batch) |> Enum.reverse() |> List.flatten())
        end

        result
      after
        Process.delete(@batch)
      end
    end
  end

  def invalidate_spans(spans) do
    case Process.get(@batch) do
      nil ->
        flush(spans)

      pending ->
        Process.put(@batch, [spans | pending])
        :ok
    end
  end

  defp flush(spans) do
    {journal, physical} = Enum.split_with(spans, &Map.get(&1, :journal_only, false))
    :ok = Ritmica.Scheduling.JournalChanges.notify(journal, :status)
    invalidate_physical(physical, false)
  end

  defp invalidate_physical([], _), do: :ok

  defp invalidate_physical(spans, local?) do
    registration_lock(Enum.map(spans, &{&1.organization_id, &1.performer_id}), :write)

    filter =
      Enum.reduce(spans, dynamic(false), fn span, acc ->
        %{organization_id: org, performer_id: performer, starts_at: from, ends_at: to} = span

        location =
          if local?, do: dynamic([p], p.branch_id == ^span.branch_id), else: dynamic(true)

        dynamic(
          [p, b],
          ^acc or
            (^location and p.organization_id == ^org and p.performer_id == ^performer and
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

    with :ok <-
           bump(
             from(p in __MODULE__,
               join: b in subquery(Ritmica.Organizations.Directory.branch_directory()),
               on: b.id == p.branch_id,
               where: ^filter
             )
           ) do
      Ritmica.Scheduling.JournalChanges.notify(spans, :occupancy)
    end
  end

  defp bump(query, opts \\ [], signal? \\ true) do
    # Stable row order across bookings spanning multiple sessions, days or branches.
    ids =
      Repo.all(
        from(p in query, order_by: p.id, lock: fragment("FOR UPDATE OF ?", p), select: p.id),
        opts
      )

    if ids != [] do
      now = DateTime.utc_now()

      {_, rows} =
        Repo.update_all(
          from(p in __MODULE__,
            where: p.id in ^ids,
            update: [
              inc: [revision: 1],
              set: [
                generation: fragment("COALESCE(?, gen_random_uuid())", p.generation),
                claim: nil,
                claim_until: nil,
                pending_since: coalesce(p.pending_since, ^now)
              ]
            ],
            select: {p.organization_id, p.branch_id}
          ),
          [],
          opts
        )

      if signal?,
        do: Enum.each(Enum.sort(Enum.uniq(rows)), fn {o, b} -> AvailabilityScope.signal(o, b) end)
    end

    :ok
  end

  defp enqueue(row) do
    {:ok, _} =
      %{version: 1, organization_id: row.organization_id, id: row.id, revision: row.revision}
      |> new(meta: Ritmica.ActionProbe.job_meta())
      |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"version" => 1, "organization_id" => org, "id" => id, "revision" => revision}
      }) do
    case OrganizationStorage.for_organization(org, fn context ->
           project(org, id, revision, OrganizationStorage.prefix(context))
         end) do
      {:ok, _} -> :ok
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  def perform(_job), do: {:cancel, :unsupported_job}

  defp project(org, id, revision, prefix) do
    case Repo.get_by(__MODULE__, [id: id, organization_id: org], prefix: prefix) do
      %{revision: ^revision, projected_revision: projected} = row when projected != revision ->
        with {:ok, branch} <- Scope.branch(:system, org, row.branch_id, :read, prefix: prefix) do
          Scope.lock_performers(org, [row.performer_id], :read, prefix: prefix)
          intervals = Calendar.free(branch, row.performer_id, row.day)
          {:ok, publish(id, revision, intervals, prefix: prefix)}
        end

      _ ->
        {:ok, :obsolete}
    end
  end

  @doc false
  def publish(id, revision, intervals, opts \\ []) do
    intervals = Enum.map(intervals, fn {from, to} -> %{"from" => from, "to" => to} end)

    Repo.update_all(
      from(p in __MODULE__, where: p.id == ^id and p.revision == ^revision),
      [set: [projected_revision: revision, intervals: intervals]],
      opts
    )

    :ok
  end
end

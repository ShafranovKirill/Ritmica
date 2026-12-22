defmodule Ritmica.Scheduling.AvailabilityScope do
  @moduledoc false
  use Ecto.Schema

  use Oban.Worker,
    queue: :availability,
    unique: [period: :infinity, states: [:available, :scheduled]]

  import Ecto.Query
  alias Ritmica.Repo

  schema "availability_scopes" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:revision, :integer)
    field(:generation, Ecto.UUID)
    field(:first_day, :date)
    field(:last_day, :date)
    field(:next_day, :date)
    field(:pending_since, :utc_datetime_usec)
    field(:claim, Ecto.UUID)
    field(:claim_until, :utc_datetime_usec)
  end

  def ensure(org, branch, performer) do
    keys =
      for {b, p} <- [{nil, nil}, {branch, nil}, {branch, performer}],
          do: %{organization_id: org, branch_id: b, performer_id: p}

    Repo.insert_all(__MODULE__, keys, on_conflict: :nothing)
  end

  # UTC yesterday through next week includes both sides of any local date change.
  def change(org, branch, performer, opts \\ []) do
    now = DateTime.utc_now()
    today = DateTime.to_date(now)
    first = Date.add(today, -1)

    row = %{
      organization_id: org,
      branch_id: branch,
      performer_id: performer,
      first_day: first,
      next_day: first,
      last_day: Date.add(today, 7),
      pending_since: now
    }

    update =
      from(s in __MODULE__,
        update: [
          inc: [revision: 1],
          set: [
            pending_since: fragment("COALESCE(?, EXCLUDED.pending_since)", s.pending_since),
            first_day: fragment("LEAST(?, EXCLUDED.first_day)", s.first_day),
            next_day: fragment("LEAST(?, EXCLUDED.first_day)", s.first_day),
            last_day: fragment("GREATEST(?, EXCLUDED.last_day)", s.last_day),
            claim: nil,
            claim_until: nil
          ]
        ]
      )

    Repo.insert_all(
      __MODULE__,
      [row],
      opts ++
        [on_conflict: update, conflict_target: [:organization_id, :branch_id, :performer_id]]
    )

    :ok
  end

  def signal(org, branch) do
    {:ok, _} =
      new(%{version: 2, organization_id: org, branch_id: branch},
        meta: Ritmica.ActionProbe.job_meta()
      )
      |> Oban.insert()

    :ok
  end

  alias Ritmica.OrganizationStorage
  alias Ritmica.Scheduling.{AvailabilityBuild, Calendar, Scope}
  @max_id 9_223_372_036_854_775_807

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"version" => 2, "organization_id" => org, "branch_id" => branch} = args
      })
      when map_size(args) == 3 and is_integer(org) and org in 1..@max_id and is_integer(branch) and
             branch in 1..@max_id do
    case rebuild(org, branch) do
      {:ok, :busy} -> {:snooze, 1}
      {:ok, _} -> :ok
      {:error, reason} when reason in [:not_found, :invalid_range] -> {:cancel, reason}
      error -> error
    end
  end

  def perform(_), do: {:cancel, :unsupported_job}

  @doc false
  def rebuild(org, branch, checkpoint \\ fn _ -> :ok end, lease_seconds \\ 30) do
    if Repo.in_transaction?(),
      do: raise(ArgumentError, "rebuild requires independent transactions")

    with {:ok, {prefix, [_ | _] = rows}} <- claim(org, branch, lease_seconds),
         :ok <- checkpoint.(:claimed),
         {:ok, {versions, facts}} <- snapshot(org, branch, prefix, rows) do
      result = AvailabilityBuild.calculate(facts)
      :ok = checkpoint.(:calculated)

      outcome =
        OrganizationStorage.run(org, fn ->
          if Repo.organization_prefix() == prefix and versions(rows, true) == versions do
            count =
              Enum.sum(
                for row <- rows do
                  key = {row.performer_id, row.day}

                  AvailabilityBuild.publish(
                    row,
                    Map.fetch!(versions, row.performer_id),
                    Map.fetch!(result, key)
                  )
                end
              )

            signal(org, branch)
            {:ok, count}
          else
            if Repo.organization_prefix() == prefix do
              token = hd(rows).claim

              Repo.update_all(from(d in AvailabilityBuild.pending(org), where: d.claim == ^token),
                set: [claim: nil, claim_until: nil]
              )

              signal(org, branch)
            end

            {:ok, :stale}
          end
        end)

      checkpoint.(:published)
      outcome
    end
  end

  defp claim(org, branch, seconds) do
    OrganizationStorage.run(org, fn ->
      with {:ok, _} <- Scope.branch(:system, org, branch, :read) do
        # Serialize admission across nodes, never hold the lock during calculation.
        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1,0))", [
          "availability-quota:#{org}"
        ])

        now = DateTime.utc_now()
        lease = [claim: Ecto.UUID.generate(), claim_until: DateTime.add(now, seconds)]

        if Repo.exists?(from(d in AvailabilityBuild.pending(org), where: d.claim_until > ^now)) do
          {:ok, :busy}
        else
          expand(org, branch, now, lease)
          rows = AvailabilityBuild.take(org, branch, now, lease)
          for row <- rows, do: ensure(org, branch, row.performer_id)
          {:ok, {Repo.organization_prefix(), rows}}
        end
      end
    end)
  end

  defp expand(org, branch, now, lease) do
    scope =
      Repo.one(
        from(s in __MODULE__,
          where:
            s.organization_id == ^org and s.branch_id == ^branch and
              not is_nil(s.pending_since) and (is_nil(s.claim_until) or s.claim_until <= ^now),
          order_by: [s.pending_since, s.id],
          limit: 1,
          lock: "FOR UPDATE SKIP LOCKED"
        )
      )

    if scope do
      last =
        case AvailabilityBuild.plan(scope.first_day, scope.next_day, scope.last_day) do
          {:ok, date} -> date
          :invalid_range -> Repo.rollback(:invalid_range)
        end

      scope = Repo.update!(Ecto.Changeset.change(scope, lease))
      progress = AvailabilityBuild.expand(scope, last)

      {1, _} =
        Repo.update_all(
          from(s in __MODULE__,
            where: s.id == ^scope.id and s.claim == ^scope.claim and s.revision == ^scope.revision
          ),
          set: progress ++ [claim: nil, claim_until: nil]
        )

      signal(org, branch)
    end
  end

  defp snapshot(org, branch, prefix, [first | _] = rows) do
    Repo.transact(fn ->
      Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")

      OrganizationStorage.run(org, fn ->
        with true <- Repo.organization_prefix() == prefix,
             {:ok, location} <- Scope.branch(:system, org, branch, :read) do
          facts =
            Calendar.period_facts(
              location,
              Enum.map(rows, & &1.performer_id),
              Date.range(first.day, first.day),
              0
            )

          {:ok, {versions(rows, false), facts}}
        else
          _ -> {:error, :route_changed}
        end
      end)
    end)
  end

  defp versions([first | _] = rows, lock?) do
    people = Enum.map(rows, & &1.performer_id)

    query =
      from(s in __MODULE__,
        where:
          s.organization_id == ^first.organization_id and
            (is_nil(s.branch_id) or
               (s.branch_id == ^first.branch_id and
                  (is_nil(s.performer_id) or s.performer_id in ^people))),
        order_by: [asc_nulls_first: s.branch_id, asc_nulls_first: s.performer_id]
      )

    scopes =
      Repo.all(if lock?, do: lock(query, "FOR SHARE"), else: query)
      |> Map.new(&{{&1.branch_id, &1.performer_id}, &1})

    c = Map.fetch!(scopes, {nil, nil})
    b = Map.fetch!(scopes, {first.branch_id, nil})

    Map.new(people, fn id ->
      r = Map.fetch!(scopes, {first.branch_id, id})

      {id,
       %{
         company_generation: c.generation,
         company_revision: c.revision,
         branch_generation: b.generation,
         branch_revision: b.revision,
         rule_generation: r.generation,
         rule_revision: r.revision
       }}
    end)
  end
end

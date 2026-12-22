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

  # This queue is disabled until the rebuild worker is installed.
  @impl Oban.Worker
  def perform(_), do: {:snooze, 60}
end

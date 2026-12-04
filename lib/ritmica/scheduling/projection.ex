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

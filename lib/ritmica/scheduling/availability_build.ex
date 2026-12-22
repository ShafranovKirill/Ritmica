defmodule Ritmica.Scheduling.AvailabilityBuild do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Scheduling.Calendar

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
    field(:built_at, :utc_datetime_usec)
    field(:format_version, :integer)
    field(:built_generation, Ecto.UUID)

    for level <- [:company, :branch, :rule] do
      field(:"#{level}_revision", :integer)
      field(:"#{level}_generation", Ecto.UUID)
    end

    for intervals <- [:working, :breaks, :free], do: field(intervals, {:array, :map})
    field(:pending_since, :utc_datetime_usec)
    field(:projected_revision, :integer)
    field(:intervals, {:array, :map})
  end

  @limit 7
  def pending(org) do
    from(d in __MODULE__, where: d.organization_id == ^org and not is_nil(d.pending_since))
  end

  # Transfer work to durable day rows before advancing the cursor. A full
  # page may end halfway through a date, so revisit it until drained.
  def plan(first, cursor, last) do
    if Date.diff(last, first) in 0..365 and Date.diff(cursor, first) >= 0 and
         Date.diff(last, cursor) >= 0 do
      {:ok, Date.add(cursor, min(6, Date.diff(last, cursor)))}
    else
      :invalid_range
    end
  end

  def expand(scope, last) do
    first = scope.next_day

    {revision, generation} =
      if scope.performer_id,
        do: {:rule_revision, :rule_generation},
        else: {:branch_revision, :branch_generation}

    query =
      from(d in __MODULE__,
        where:
          d.organization_id == ^scope.organization_id and d.branch_id == ^scope.branch_id and
            d.day >= ^first and d.day <= ^last and not is_nil(d.generation) and
            is_nil(d.pending_since) and
            (is_nil(d.built_revision) or field(d, ^revision) != ^scope.revision or
               field(d, ^generation) != ^scope.generation),
        order_by: d.id,
        limit: @limit,
        lock: "FOR UPDATE",
        select: d.id
      )

    query =
      if scope.performer_id,
        do: where(query, [d], d.performer_id == ^scope.performer_id),
        else: query

    ids = Repo.all(query)

    Repo.update_all(from(d in __MODULE__, where: d.id in ^ids),
      set: [pending_since: scope.pending_since]
    )

    cond do
      length(ids) == @limit -> [next_day: first]
      last == scope.last_day -> [first_day: nil, next_day: nil, last_day: nil, pending_since: nil]
      true -> [next_day: Date.add(last, 1)]
    end
  end

  def take(org, branch, now, lease) do
    queue =
      from(d in pending(org),
        where: d.branch_id == ^branch and (is_nil(d.claim_until) or d.claim_until <= ^now),
        order_by: [d.pending_since, d.id]
      )

    # Bound the candidate set before grouping. Filtering by date in SQL
    # can scan every pending row for sparse calendars.
    page =
      Repo.all(
        from(d in queue, limit: @limit, lock: "FOR UPDATE SKIP LOCKED", select: {d.id, d.day})
      )

    case page do
      [] ->
        []

      [{_, day} | _] ->
        ids = for {id, ^day} <- page, do: id

        {_, rows} =
          Repo.update_all(from(d in __MODULE__, where: d.id in ^ids, select: d), set: lease)

        Enum.sort_by(rows, & &1.id)
    end
  end

  def calculate(facts) do
    {schedule, _} = Calendar.calculate(facts)

    Map.new(schedule, fn {key, fields} ->
      {key,
       Map.new(fields, fn {name, spans} ->
         {name,
          Enum.map(spans, fn {a, b} ->
            true = is_integer(a) and is_integer(b) and a < b
            %{"from" => a, "to" => b}
          end)}
       end)}
    end)
  end

  def publish(row, versions, result) do
    now = DateTime.utc_now()

    query =
      from(d in __MODULE__,
        where:
          d.id == ^row.id and d.organization_id == ^row.organization_id and
            d.generation == ^row.generation and d.revision == ^row.revision and
            d.claim == ^row.claim and d.claim_until > ^now
      )

    attrs = Map.merge(versions, result) |> Map.to_list()

    {count, _} =
      Repo.update_all(query,
        set:
          attrs ++
            [
              built_generation: row.generation,
              built_revision: row.revision,
              format_version: 2,
              built_at: now,
              pending_since: nil,
              claim: nil,
              claim_until: nil
            ]
      )

    count
  end
end
